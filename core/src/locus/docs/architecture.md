# Locus architecture and plan

Locus is an exact boundary-representation (B-Rep) solid modelling kernel in Zig. It is the
engine behind KupCAD's `engine: :brep`, and a library in its own right: nothing in Locus
imports KupCAD, and anything that can call Zig (or, later, C) can use it.

This document is the plan for building it. It records the state of the code, the design
decisions and why they were made, the modules and their contracts, how the work is tested,
and the order it is done in. It replaces the earlier `docs/README.md` and `architecture.md`,
which described a version of the kernel that was deleted in September 2026 (§2).

Sources behind the decisions: Stroud, *Boundary Representation Modelling Techniques*
(2006, cited "S p.N"); Hoffmann, *Geometric and Solid Modeling* (1989, "H p.N"); Piegl &
Tiller, *The NURBS Book* 2nd ed. ("A2.1" = algorithm numbers); Farin, *Curves and Surfaces
for CAGD* 3rd ed. and the *Handbook of CAGD* ("HB ch.N"); de Berg et al., *Computational
Geometry* 3rd ed. ("BKOS p.N"); Ericson, *Real-Time Collision Detection* ("RTCD p.N");
the OCCT, SMLib/usd-brep, SolveSpace and libfive sources.

---

## 1. Goals and non-goals

**Goals**

1. Exact geometry: a cylinder is a cylinder, a circle a circle, a boolean of two exact
   solids an exact solid whose faces lie on the input surfaces (H p.70). Approximation is
   allowed only where no closed form exists (a general intersection curve), and is then
   recorded with its tolerance.
2. Every operation returns a valid solid or a clear error. Never a stand-in, never a
   repaired guess, never a hang.
3. Deterministic: the same inputs give the same bytes on every platform and thread count.
4. Usable by KupCAD through a thin adapter (`kernel/engines/brep/driver.zig`), and by
   other programs through the same Zig API (and a C API later). In KupCAD a script means
   the same on either engine: same options, same results, same refusals, checked by
   tests (§9.3).
5. Small enough for a small team to understand whole. OCCT's modelling toolkits are ~1M
   lines; SolveSpace's whole NURBS kernel is 6.6k. Locus aims at the order of 30–40k lines
   including tests, by choosing what not to build (below).

**Non-goals (YAGNI)**

- Non-manifold topology (radial edges, wire and vertex shells). Booleans that would need
  them return several shells or bodies instead (S p.126–127, p.122 on radial-edge
  ambiguity).
- A general healer for foreign B-Reps. Locus produces valid output or fails; SMLib's
  20-stage healer exists to repair its own and others' results, and its known issues are
  mostly the healer's (usd-brep `KNOWN_ISSUES.md`).
- Feature history, constraints, assemblies, rendering. KupCAD's DAG owns history.
- Per-entity "tolerant" modelling in ACIS's sense. One tolerance per body (§6).
- Implicit (F-rep) modelling inside Locus. libfive shows offsets and blends are easy in
  F-rep, but the way back to a B-Rep is lossy; KupCAD already has Manifold for mesh-only
  results.
- Floating-point formats other than `f64`; exact rational arithmetic for constructions
  (H p.124–137: fine for planes, breaks on rotations and quadrics).

---

## 2. Where the code is today

**2026-11-06, M0 in progress.** The skeleton described below was replaced, item by item of
`backups/locus-plan/MILESTONES.md`, by the model of §5 on branch `locus-next`: the layout
of §4 stands, every public operation takes `*Diagnostics` and `Options`, the checker is
the oracle of every test, and KupCAD's driver runs on it. What the driver still refuses
(`supports`) is what M1–M5 build. The paragraphs below describe the skeleton as it was on
2026-11-02, for the record of what was wrong with it.

`core/src/locus` held 6,136 lines. What worked: typed indices and the two arenas,
half-edges with twins, Euler operators `mev/mef/kef/kev/kemr`, a validity checker,
primitive builders (box, cylinder as two half-faces with seam edges, square, circle,
polygon, even-odd polygons, polyhedron), transforms, quickhull, a flat AABB BVH, a
checkpoint/rollback, point interning by linear scan, an Eigen bridge (Levenberg–Marquardt,
determinants, PCA normal, exact `orient2d`/`incircle`), a STEP writer for planes,
cylinders, circles and lines, JSON snapshot fixtures, and a `parallelFor` over oneTBB.

What is a stub returning a fixed value: booleans (3D and 2D), extrude, revolve, loft,
trim/split by plane, slice, tessellation, projection, face queries, volume, area, genus,
bounding box, Minkowski. KupCAD's driver refuses all of them through `supports`.

Defects in what exists, each fixed by the model in §5: no edge entity, so an edge's
parameter interval and tolerance have nowhere to live (a `CircleArc` is a full circle); the
face→loops `(start, len)` ranges break when `kemr` adds a loop to a face that isn't last;
the sphere is a 16×8 faceted polyhedron; transforms copy only lines and planes; NURBS
evaluation is recursive Cox–de Boor without span search, derivatives or knot insertion;
point projection on NURBS is a 9×9 grid search; the Euler check accepts any even χ ≤ 2;
interning is O(n²); the docs described a deleted implementation.

**The first attempt.** Between 2026-09-04 and 09-19 Locus had 14,635 lines: a boolean
built from face slicing by 3D segments followed by vertex welding and coplanar merging,
an LM-driven NURBS surface–surface marcher, a Bowyer–Watson tessellator, sweeps,
fillets, a healer, stress and fuzz tests. Commit `75b68678` removed it deliberately: the
decision was to finish the language and the mesh kernel first and come back to the B-Rep
once it was clear what KupCAD needs from it, and the first attempt had been built without
a plan. Its tests are still instructive: 21 "Hang Test" cases in the healing suite alone,
and "Healed Solid Fails Manifold Validation". The pipeline split faces first and repaired
afterwards, with no invariant the intermediate states satisfied, so each fix exposed
another cycle. This plan keeps the model valid between every step (S p.125), decides each
geometric incidence once (H p.81–82), never repairs inside an operation, and bounds every
traversal by construction.

---

## 3. Principles, made concrete

Each principle is a rule the code is held to, not a slogan.

**Priorities: deterministic boundaries and kernel stability first** (Leo, 2026-11-13).
Where they conflict with a feature, a speed-up or a milestone's date, these win.
- *Deterministic boundaries*: every configuration at a tolerance's boundary is decided
  once, by one computation, and every later step defers to it: the paves decide what lies
  on a face's boundary, an edge meets a plane once (at the pave it already has there) and
  another edge once (at a pave both have), the
  checker takes "on a plane" as the boolean took it. A distance at the tolerance to
  rounding, which two computations would decide two ways, is refused, naming the entities
  (D27), never guessed. The same input gives the same output, the same refusal and the
  same finding on every target (§6).
- *Kernel stability*: no operation crashes, hangs, leaks or returns a body the checker
  fails; every result is valid or a clean error naming its stage and entity. Every loop is
  bounded by entity counts or `Limits`; every fuzz target runs under a wall-clock bound
  per run, and every find, a panic or a hang among them, leaves a `replay:` line that
  becomes a regression test (§9.2). A stability find is fixed before the next feature.

**Data-oriented design**
- Entities live in struct-of-arrays arenas addressed by typed `u32` indices (`enum(u32)`);
  no pointers between entities, ever. Relationships that are one-to-many (face → loops,
  shell → faces, body → shells) are intrusive index lists (`first`, `next`), so inserting
  a loop into any face is O(1). Read-only consumers (tessellation, export, BVH build) may
  build compressed ranges from them when it pays.
- Geometry is one array per kind (`planes`, `cylinders`, …, `nurbs_surfaces`), referenced
  by a packed `{kind: u8, index: u24}`. Dispatch is one `switch` per batch, exhaustive at
  compile time, not a vtable per entity.
- Algorithms produce their intermediate state as tables (intersection events, paves,
  fragments, classifications) that can be dumped and tested, not as recursion.
- Deletion is a tombstone bit; `compact()` renumbers once at the end of an operation and
  returns the remap tables (SolveSpace's `newH`).

**SOLID**
- *Single responsibility*: one module per concern (§4). The boolean orchestrator contains
  no geometry; the intersector knows no topology; the checker mutates nothing.
- *Open–closed*: adding a surface kind means a new array, a new `switch` arm in the
  evaluator (the compiler lists every place), and nothing in topology or booleans.
- *Liskov*: every curve and surface honours one parametric contract (§5.1): domain,
  periodicity, evaluate, derivatives, normal, project, bounds. Algorithms are written
  against that contract.
- *Interface segregation*: a host sees `Body`, the operations, `Tolerance`, `Resolution`,
  and the result types. Nothing else is `pub` at the root.
- *Dependency inversion*: Locus imports only `std`. The host supplies the allocator and,
  optionally, a `Parallel` work-splitter. No global state, no `std.log` decisions.

**KISS**
- Analytic first: planes, cylinders, cones, spheres, tori, lines, circles, ellipses, plus
  two exact swept surface kinds (linear extrusion and revolution of a curve) cover every
  primitive KupCAD makes and every extrude/revolve of a sketch of lines and arcs. NURBS is
  reached only by lofts, sweeps along paths and general intersections.
- Faces are never periodic: a cylinder is two half-faces, a sphere two hemispheres. Every
  face's UV domain is a plain box with no wrap, so every 2D algorithm works unchanged
  (§5.4, decision D7).
- Approximate where there is no closed form (general surface intersections, their
  pcurves) and say so with a tolerance, rather than adding machinery to avoid it.

**DRY**
- One face-splitting engine (the UV map overlay, §7.3) serves sketch booleans, 3D boolean
  imprinting, plane sections and projection.
- One point-in-body classifier serves booleans, `contains?`, face classification and shell
  nesting. One evaluator dispatch serves everything that touches geometry.
- One checker is the oracle in tests, the `problem()` answer for hosts, and the debug
  assertion after every operation.

**YAGNI**: §1's non-goals, and within each milestone the "later/never" lists of §10.

**TDD**
- Every algorithm lands with its unit tests first, seeded from the books' worked examples
  (NURBS Book Ex 5.1 knot insertion, Ex 7.2 nine-point circle; BKOS's degenerate sweep
  inputs; Stroud's cube built five ways, S fig 4.1–4.5).
- Every operation's tests end with `check.all(body)` and the property suite (§9).
- A bug fix lands with the test that fails without it.

---

## 4. Package layout and dependencies

Locus is a Zig package with its own `build.zig` and `build.zig.zon`, kept as
`core/src/locus/` inside the KupCAD monorepo for now (one checkout, one CI, one place to
keep the adapter in sync) and consumed by `core/build.zig` as a path dependency
(`b.dependency("locus", .{})`). Extraction to its own repository is planned for later and
must need no code change, which is why the package boundary is drawn now. KupCAD's
adapter (`core/src/kernel/engines/brep/driver.zig`) stays in KupCAD; KupCAD continues to
import `locus.Resolution` for the shared curve-cutting rule.

Locus is pure Zig. The two C++ files go: the Levenberg–Marquardt solver, 3×3
determinants and the principal axes are small Zig routines (Jacobi eigenvalues for a
symmetric 3×3 is ~60 lines); the exact predicates are a Zig port of Shewchuk's adaptive
`orient2d`/`incircle`/`orient3d`; `parallelFor` becomes a `Parallel` interface the host
implements (KupCAD's with oneTBB, the default serial). Removing Eigen and TBB from Locus
is what makes it buildable alone and for WebAssembly without flags.

C or C++ is not banned (Leo, 2026-11-06): a library may be linked when all three hold —
it gives the codebase more than writing the piece in Zig would, it costs nothing in
portability (KupCAD runs as a CLI, as a library and as WebAssembly, and Locus with it), and
it closes no door for the kernel's future. None of M0's pieces meets the first test: the
numerics are a few hundred lines, the exact predicates exist in no library we could link,
and threads are the host's to supply. A library that does meet all three is added as a
decision in §11 with the reasons, and stays behind the host (as oneTBB does, through
`Parallel`) wherever it is not pure in wasm.

**Targets**: native (Linux, macOS, Windows) and `wasm32` (KupCAD's browser and desktop
builds carry the B-Rep engine, STEP export included). On wasm there is no threading and
no file system: the host's `Parallel` is the serial default, every operation is a pure
function of its inputs, and nothing in Locus touches `std.fs`, `std.Thread` or the
environment. Workers in the browser can later implement `Parallel` without a change to
Locus. Memory is tighter on wasm32 (KupCAD runs scripts under a heap limit there):
operations allocate through the caller's allocator only, free intermediates as each phase
ends, and never hold a second copy of a body beyond the result. Locus's tests run under
wasmtime in CI as KupCAD's do.

```
locus/
  build.zig  build.zig.zon
  src/
    root.zig          public API: Body, Tolerance, Resolution, ops, results, check, io
    math/             vec.zig mat.zig predicates.zig (exact orient/incircle) ray_crossing.zig (point in a loop of lines and arcs) area.zig (a ring's signed area, about its first point, with its rounding) solve.zig (Newton, LM, Jacobi) union_find.zig (groups joined two by two) numbering.zig (some of a table numbered anew)
    tolerance.zig     Tolerance, Resolution
    geometry/         types.zig curves.zig pcurves.zig surfaces.zig nurbs.zig arena.zig runs.zig (the fewest runs of a chain) extract.zig (the records a part uses) meeting.zig (where a line and a circle, and two circles, cross)
    topology/         types.zig body.zig euler.zig traverse.zig check.zig tags.zig bbox.zig integrals.zig smooth.zig (the vertices that decide nothing) winding.zig (how far a loop turns about a point) extract.zig (some shells as a body of their own)
    spatial/          aabb.zig grid.zig (hashed welding grid) bvh.zig (preorder flat) treap.zig (ordered sequence, interval tree) collect.zig (what a search found, listed) scan.zig (the tests' reference scan)
    sketch/           region.zig overlay.zig offset.zig cells.zig (what each region of an offset is needed for) hull.zig contours.zig
    construct/        primitives.zig sweep.zig (extrude, revolve) loft.zig sew.zig
    intersect/        curve_surface.zig surface_surface.zig planar_faces.zig march.zig events.zig
    boolean/          pave.zig imprint.zig classify.zig select.zig simplify.zig pipeline.zig section.zig
    local/            offset.zig shell.zig chamfer.zig fillet.zig
    measure/          mass.zig
    query/            point_in_body.zig raycast.zig distance.zig faces.zig overlap.zig
    mesh/             edges.zig triangulate.zig neighbours.zig walls.zig within.zig
                      tessellate.zig
    io/               step_write.zig step_read.zig body_json.zig debug_obj.zig
    parallel.zig
    work.zig          the work counters the complexity guards read (test builds only)
  test/               corpus/ (named degenerate cases) fixtures/ bench/
  docs/               architecture.md README.md
```

Tests sit beside their sources as `*_test.zig` (the repository's convention) and are
registered in `root.zig`; `zig build test` in `locus/` runs them alone.

Allowed import direction, enforced by a layering test as KupCAD's `layering_test.zig`:
`math, tolerance` ← `geometry` ← `topology, spatial` ← `sketch, construct, intersect,
measure, query, mesh, io` ← `boolean, local` ← `root`. Nothing imports upward; `io` and
`check` import no operation (an operation may import `io` for its trace, §12); `topology`
may use `spatial`'s indexes (the checker's), never the other way (Leo, 2026-12-07).

```mermaid
flowchart TD
    root["root.zig<br/>the public API"]
    top["boolean/ · local/"]
    ops["sketch/ · construct/ · intersect/ · measure/ · query/ · mesh/<br/>the operations, one layer: each may use the others"]
    io["io/<br/>STEP, the body as JSON, traces"]
    model["topology/ · spatial/<br/>the body, Euler operators, the checker · boxes, grid, BVH"]
    geometry["geometry/<br/>curves, surfaces, pcurves, NURBS, the interned records"]
    base["math/ · tolerance.zig · diagnostics.zig · parallel.zig · work.zig<br/>the leaves: nothing of Locus imported"]
    root --> top
    top --> ops
    top --> io
    ops --> io
    ops --> model
    io --> model
    model --> geometry
    geometry --> base
```

An arrow points at what a layer may import, with everything below that. The table itself is
`RULES` in `src/source_test.zig`, which fails on any import outside it.

### 4.1 The shape of every public function

Zig errors carry no payload, so every operation takes a `*Diagnostics` and returns an
error set: `fn boolean(allocator, a: *const Body, b: *const Body, op, options, diag:
*Diagnostics) Error!Body`. The error names the class (`InvalidInput`, `Degenerate`,
`NotRepresentable`, `TooSmallEdge`, `IntersectionFailed`, `NotValid`, `Canceled`,
`OutOfMemory`, …); `Diagnostics` holds the findings and warnings with their entities and
measured values. A host that ignores diagnostics still gets a precise error; one that
reads them gets the entity (KupCAD's error line can then name the face).

An operation refuses at its first refusing decision, and where decisions come in an
order no measure gives (every pair of faces of the operands asked in one place, the pairs
of edges as near and as steep to rounding, the result's faces met pairwise by the overlap
rules) that order is the order the operands store their entities in. Such a set gathers
its refusals as it is decided and reports the first by one precedence
(`diagnostics.Refusals`, `Code.outranks`, `REFUSAL_PRECEDENCE`): a fault, a guard or a
limit first, then features nearer than the minimum feature size (`below_feature_size`,
`mixed_tolerance`), its particular forms at one merged vertex and along one edge
(`gap_too_large`, `edge_too_short`), a result refused by design (`pinched`,
`sliver_face`), and D27's band last (`at_tolerance`), which says only that one decision
could go either way. Taken as the first found, the same operands stored in another order
were refused with another code (the edge matrix's renumbered-operand move, 2026-12-13:
plates nudged, `at_tolerance` and `edge_too_short`; a box at a gapped top,
`at_tolerance` and `below_feature_size`); OCCT's pave filler likewise decides an
interference class's pairs on their own and collects their alerts before it stops
(`BOPAlgo_Options::AddError`, `HasErrors` after each class). The checks that refused at
the band only once nothing was decided past it (`commonBlocks`, the overlap
rules' pinch after a crossing) are that rule's first cases and take the one owner.

Every such set takes the owner, never a loop's own order (the audit of 2026-12-14):
the paves' vertex–edge (each merged vertex, and each near edge of one, `vertexEdge`,
`onEdges`), vertex–face (`vertexFace`, `onFaces`, the near faces in their storage order,
not the tree's visit) and the minimum feature size at merged vertices (`featureSize`:
each vertex, each near face and each pair of them); the imprint's faces (`imprint.run`)
and a slice's (`section.slice`); the provenance's groups of one plane (`samePlanes`), its
shared pieces and tied blocks (`sharedLines`, `tiedLines`); the edges where the result's
solids touch (`pairTouching`); the checker's failures on a result (`refuseInvalid`: a
fault before a sliver, of two faults one); the short edges' clusters, each settled
against the body as the paves left it before any collapses (`simplify`). Taken as the
first found, two tetrahedra's apexes near a box's edge, one its reach from the edge to
rounding and one in its end strip, were refused `at_tolerance` as stored and
`edge_too_short` with the second operand renumbered; two over a frustum's top,
`below_feature_size` and `at_tolerance`. The 2D overlay's errors carry no finding until
their caller names them (`overlay.refusal`), so its sets keep the error whose code
(`overlay.codeOf`, `weld_set.codeOf`) outranks (`diagnostics.Outranking`): the welder's
components (`weld_set`), the welded circles (`weld_circles`), the lens groups and a
lens's members (`mergeLenses`, `lensKeeper`); and a sketch boolean's build and its
features of two sheets nearer than the minimum feature size are one set, no longer the
build's band first.

A choice among candidates no order ranks is a set decision too, never the first found
(the audit of 2026-12-14, step 4). A point the paves weld (an operand's vertex in
vertex–vertex, a crossing in `weld`) one with two or more merged vertices is decided over
all of them (`pave.Filler.oneOf`): two of them not one with each other make the point one
with both while they are apart, the non-transitive case no decision of the tolerance makes
consistent, refused `below_feature_size` as the 2D welder's `NotOnePoint` is; when all are
one with each other, the nearest by the exact measure (its reach less its distance), two
as near to rounding (`canonical.tieToRounding`) refused `at_tolerance`. The least index
took it before: the first operand's vertex before the second's, and one operand's vertices
or crossings in storage order (P4). A tied set of crossings (edge–edge's pairs as near
and as steep, edge–face's as steep, to rounding) is decided against the paves as they
stood before the set: what each makes (`pierced`, `pairMeets`) is read once, for its ball
(`tiedBalls`, `tiedCrossings`), and the crossing is made from that reading, never asked
again after an earlier member of the set has paved; asked again, an earlier member's
vertex put on a later one's edge made that one a pave of it in one order and its own
vertex in the other (P5, P6). The nearest line has one owner, `canonical.nearestLine`, for a run's joined
edge (`simplify.hold`), a piece several edges hold (`pipeline.Provenance.sharedLine`), a
tied common block's two lines (`Provenance.tiedLines`, its tie the line between them) and a
line group of the interner's set, decided over the set, never by a running pair (Leo
2026-12-15, a freeze exception: ju and kf are one class). The as-near set is every record
within `canonical.tieToRounding` of the least height off the faces (the group's farthest
point's distance for the interner): anchored at the least, so neither the visiting order nor
a chain of ties within the band changes who is in it. A set of one record (members
bit-identical) is that record; a set of two or more records is a tie, the line through the
stretch's ends (through the group's farthest ends, its direction's first non-zero component
positive, `canonical.unoriented`, for the interner), whether they are two lines (gk, hz),
one line given from two origins or ways (S16), or one line only to the largest band
(`canonical.largestBand`). Within the set the ends' distances summed, then the height, then
the records' coordinates (the two feet in coordinate order, alike whichever way the
stretch is walked) name a representative, what a caller measures a refusal against. A
record holding a run only at the tolerance and as near refuses it unless it is a record of
the set bit for bit (`hold`, S1): holding, any other would make the set a tie, so skipped as
one line with the representative it kept a record in one frame and the line through the
ends in another, or made the run or refused it by which of two tied records stood for the
tie; and a tied block's two lines one line only to the largest band kept the first
operand's, A's line in A ∪ B and B's in B ∪ A (find kf's review). A running nearest read the exact height first: kf's
two records, step 2's horizontal line and a plate's turned 1e-6, mirror images about the
run's middle plane, were as high exactly and read 2e-16 apart one way as stored and the
other with the chain renumbered, 4.9e-7 apart at one end and so "one place" to the largest
band, and the run took either, the area 1.1e-7 apart; before, a strict `<` kept the one
asked first (S2, S3), the least member's (S16), and feet read exactly took one line from
two origins for two (ju). Read to rounding pair by pair, three records spread over the band
and ranked the other way by the ends gave each order its own nearest. Planes keep their own
rank and the middle plane (`intern_set`'s `PlaneKind`); pairs of ends exactly as far apart
stand at each side's middle, as site 33's tied ends.
Edge–face's pave on the face (`paveOnFace`) asks an edge's paves nearest first, those as near
to rounding as one set: two on the face are both where the edge meets it and both are found
on it, three are refused `at_tolerance`; asked in the order the paves were added, a strict
`<` kept the first of two as near, and a farther pave could refuse only when added before
the nearest (P7).
A coplanar group's planes alike (told apart only by the operands' order or the faces'
indices) take their middle plane (`Provenance.middleOf`), each extreme the set of planes at
it exactly; one plane to rounding but not exactly, the middle plane too (Leo, 2026-12-16,
find kh): the first operand's plane remains for exact equality only, where it is every
face's, read from the records alone (one normal and one offset along it, bitwise), never
from a height at the group's centroid, which the operands' order sums. Owner: `Provenance.middleOf` in `boolean/pipeline.zig`. The first operand's plane
there was a choice of the operands' order that moved the group by up to `largestBand`
(1.4e-6 at a zone of 1e-4), and a reading decided later at this placement's rounding read
it: two plates' bottoms 1.45e-12 apart, a turned plate's corner the tolerance under them
on the result face's boundary by a merged edge's reach, clearly within the lower plane and
at the tolerance to rounding of the upper, made one way round and refused `at_tolerance`
the other by the result's overlap rules. Find iq's union, whose first operand's plane the
tie had kept apart as pressing a side to rounding, is refused `at_tolerance` either way
round now: that plane would move the middle. Before, the first operand's faces on two
planes took their middle (S4): an earlier union's two box tops 1e-12 to 3e-9 apart under
a third box's top took the lower face index's, the union's volume 2.125 as stored and
2.12500000675 renumbered. Ordering the candidates by their exact measures (how far a
plane moves the group, how far the centroid lies off it) before the operands' order was
tried and dropped: two tops a hair apart move the group alike, and the exact measures
then differ by rounding alone, so the choice turned with the solids moved whole.

`Options` is per operation and always has `tolerance: ?Tolerance` (null: the bodies'),
`limits: Limits`, `cancel: ?*const std.atomic.Value(bool)`, `parallel: ?Parallel` and
`trace: ?Trace` (§12).
`Limits` bounds every iteration a bad input could lengthen: Newton trials, marching
steps, subdivision depth, curve-fit points, faces per body, entities per arena (KupCAD's
`max_newton_trials` and `max_marching_steps` come from here; the loops are bounded by
construction, the limits make the bounds explicit). The cancel flag is checked between
phases and every few hundred marching or sweep steps, and a cancelled operation returns
`error.Canceled` with its inputs untouched and nothing allocated; KupCAD's language
server cancels a preview on every keystroke and today has to kill the worker when the
mesh kernel cannot stop.

Inputs are validated at the boundary: finite numbers, positive sizes, `t0 < t1`, bodies
that pass the structural checker; a violation is `error.InvalidInput` with a message,
never an assertion (assertions are compiled out of release builds). Bodies are immutable
once returned, so they can be read from any thread; the allocator a host passes must be
thread-safe when it also passes a threaded `Parallel`. Because Locus allocates only
through the caller's allocator, KupCAD can hand it its counting allocator and, for the
first time, include the kernel's memory in the script's memory limit (Manifold's C++
allocations never counted).

Every public function's doc comment states what it assumes, what it returns, how it can
fail and roughly what it costs, in the plain style of KupCAD's own docs.

**Licensing.** The reference kernels are sources of ideas, not code: OCCT is LGPL,
SolveSpace GPL-3, SMLib proprietary, libfive MPL-2, SolidCraft MIT or Apache-2.0 (read for
its test apparatus and record rules, 2026-11-07). Nothing is copied from them. Shewchuk's
predicates are public domain and are ported; the books' algorithms are reimplemented from
their descriptions.

---

## 5. The model

### 5.1 Geometry

All geometry is parametric, in millimetres and radians, with STEP Part 42's
parameterizations so that export is a transliteration and import a lookup (usd-brep's
schema keeps the same convention). Right-handed, column vectors, counter-clockwise
positive; normals transform by the inverse transpose; a mirror flips `same_sense`.
A mirror leaves frames left-handed (`Frame.sign`), and the handedness enters a turn in a
plane in one place, `Frame.turn` (`x × y`): an arc runs counter-clockwise in a plane's
coordinates when its circle turns about it (`Circle.ccwAbout`), and a planar face's outward
normal is it by the face's sense (`Plane.outward`); a site that read an arc against `z`
overlaid a mirrored face as the wrong region (the audit of 2026-12-06, H1). STEP's surfaces
are right-handed about the axis written, so every frame's surface, a revolution's too, is
written `flipped` by the frame's sign (G4).
A map is a similarity as given when its matrix is one to rounding (64 ulps: `geometry/transform.classify`), and is
taken for the similarity nearest it when that moves no point of the body by more than the
zone (`nearSimilarity`: its departure times the body's reach from the origin; the orthogonal
polar factor by Newton–Schulz steps), a matrix typed to a few digits; past that it is the
stretch or shear it is. The limits were once the zone as a share of the scale and the angular
tolerance as a cosine: a stretch of 8e-6 passed as it was, and a cylinder 100 long went
with it, its frame off square, the checker's fault to report (`NotValid`; the audit of
2026-11-22; OCCT's `gp_GTrsf::SetForm` holds 1e-12). A similarity maps every record by
its factor, never measuring a direction again: a line's direction and an extrusion's (their
parameters scaled by the factor), as frames and circles map, so a mirror through the
origin maps a body exactly (a line renormalized under a mirror put its end 1 ulp off the
mirror image's, and a distance at D27's band was refused in place and made mirrored: find
er, 2026-11-27; an extrusion's direction alike, the audit of order and frame). A swept
surface's parameter along its generator (an extrusion's u, a revolution's v) is the
generator's, and scales as it does, by the factor for a line; each surface record's
factors are `geo_transform.surface`'s (`u_scale`, `v_scale`), which `transform` maps the
records by and scales the pcurves and boxes on them by, one rule with no list of kinds of
its own: its own list once scaled v on cylinders, cones and extrusions alone, so a scaled
revolution of a line, and an extrusion of one in u, had their pcurves off their edges and
were refused (`Degenerate`), and `geo_transform` refused the extrusion of a line under any
map that scaled it. A
similarity scales the body's length tolerances with it (`Tolerance.scaled`: `zone`,
`xsect`, `approx`; `angle` and the relative `param` kept), as OCCT's
`BRepTools_TrsfModification` scales a shape's tolerances, so every relation the body held
holds at the scale (a union holding a box's bottom 1.5e-5 off another's top, no gap,
scaled by 2, had it 3e-5 off against an unscaled 2e-5; audit of 2026-11-22). The map
rewrites the coordinates, so it re-measures every gap where it left them, with D27's band
at the size there (`cover.coverBody`; OCCT moves by a location and grows nothing), and a
gap so grown reaches farther than when the body's relations were decided, where D27's band
is the rounding only because every reach is fixed before the decisions that use it: a
solid whose gaps the map grew takes the rules of a made solid where its features are near
(`overlap.refuseNear`, `transform`'s `refuseMovedNear`), as OCCT leaves interferences its
grown tolerances make to its self-interference check (`BOPAlgo_CheckerSI`); faces they find
on each other are refused below the feature size, a relation they read at the tolerance to
rounding left to the reader, which refuses it `at_tolerance` (D27, finds dt, dy). A difference's
narrow face, its far corner's reach ending 1.7e-13 short of a wall's side in place, lay on
that side moved 3e5 out, its gap grown by the band there, 4.3e-9: `faces_intersect`, now
refused below the feature size (the locus session on 2726b34e, ia). A general
map keeps the tolerance and changes distances unevenly: its result is refused where it
brought features under the minimum (`below_feature_size` for a solid's faces, a sheet's
edges within the zone; size findings of the checker as `Degenerate`).

| Kind | Form | Domain, period |
|---|---|---|
| Line | `o + t·d`, `d` unit | `t ∈ ℝ` (mm) |
| Circle | `c + r(cos θ·x + sin θ·y)` | `θ ∈ [0, 2π)`, periodic |
| Ellipse | `c + a cos θ·x + b sin θ·y` | periodic |
| NURBS curve | clamped, degree ≤ 9, rational via 4-D control points (A3.1, A4.2) | knot span |
| Plane | `o + u·x + v·y` | ℝ² |
| Cylinder | `o + r(cos u·x + sin u·y) + v·z` | `u` periodic |
| Cone | `o + (r + v sin α)(cos u·x + sin u·y) + v cos α·z` | `u` periodic; apex at `v = −r/sin α` |
| Sphere | `c + r(cos v cos u·x + cos v sin u·y + sin v·z)` | `u` periodic, `v ∈ [−π/2, π/2]`, poles |
| Torus | `c + (R + r cos v)(cos u·x + sin u·y) + r sin v·z` | both periodic |
| Linear extrusion | `C(u) + v·d` | `u` as `C`, `v ∈ ℝ` |
| Revolution | `rotate(C(v), axis, u)` | `u` periodic |
| NURBS surface | tensor product, clamped (A3.5, A4.4) | knot box |

Parabola and hyperbola arcs (a plane cutting a cone) are stored as exact rational
quadratic NURBS (NURBS Book ch. 7: every conic arc is one), so the curve set stays small.

The parametric contract every kind implements: `domain()`, `periodic()`, `eval(t)`,
`d1(t)`, `d2(t)` (surfaces: `eval(u,v)`, `du, dv, duu, duv, dvv`, `normal`), `project(p,
seed) → param` (closed form for lines, circles, planes, cylinders, cones, spheres, tori;
an ellipse's nearest point by Eberly's bracketed root, which Newton from the point's angle
missed, stopping at the major axis's end seen from inside, the audit of 2026-11-22; Newton
with the NURBS Book's four stopping tests, §6.1, for the rest, seeded by a coarse sample,
no step of it farther from the point, and for a spline every span whose control points come
nearer than the place found halved as a Bézier piece, a piece left once its points allow no
nearer place, `Seen.nearerIn`; a point of a linear extrusion is sought as seen along `d`,
a circle or an ellipse swept askew as the ellipse it is seen as, `Ellipse.laidAlong`, and of a
face among the places between its ends, `Surface.projectWithin`), `bounds(interval) → AABB` (convex hull per span for NURBS, P3.5), and
`toNurbs()` for STEP fallback and parity tests (A7.1 circles, ch. 8 extrusion, A8.1
revolution).

NURBS code is the catalogue's "implement first" set: A2.1 FindSpan (with the `u = u_m`
rule), A2.2 BasisFuns (division-free), A2.3 DersBasisFuns, A3.1/3.2/3.5/3.6, A4.2/A4.4
rational derivatives by Leibniz, A5.1/5.3 knot insertion, A5.4/5.5 refinement, A5.6/5.7
Bézier decomposition, A7.1, A8.1, §6.1 projection, §6.5 reversal. Knots are stored as
distinct values plus multiplicities (Farin §10.8). Later: A5.8 removal (with the negative
weight check), A5.9 elevation, ch. 9 fitting, ch. 10 skinning and sweeps.

Pcurves (a coedge's image in its face's UV box) are stored explicitly for every coedge of a
face on a non-planar surface and computed on the fly on planes. They are exact where a
closed form exists (a line on a cylinder is a line in UV; a cap circle is a horizontal
line) and otherwise an approximating 2D NURBS within the `approx` tolerance, flagged. The
3D edge curve is the truth; pcurves order and triangulate (usd-brep proposal, "Trimming
curves"; OCCT's pcurve approximation). The checker verifies each pcurve lifts onto its
edge within tolerance.

The geometry arena interns points, lines and planes through a hashed grid with cell size
≥ 2·zone, welding to the first kept entry (RTCD pp. 466–474), replacing the linear scans.
Surfaces are interned too, by canonical form where one is cheap (a plane by its normal
and offset, a cylinder by axis line and radius) and by tolerance comparison otherwise, so
that "these two faces lie on the same surface" is an index compare in `simplify` (OCCT's
`UnifySameDomain` has to recover this by comparing geometry). The interner serves the
constructions (primitives, sweeps, sketches), which make geometry; the boolean does not
intern its result's geometry, it copies it by provenance (D28): what the paves found
coincident shares one record, and nothing is decided again by geometry. What the copy
costs is carried by the vertices: a vertex the paves put on an edge (by the segment
between its merged ends) has its gap grown to cover its distance from the edge's line
beyond `xsect`, as OCCT grows a vertex's tolerance (2026-11-16), up to the zone, and the
new edge's gap the rest (`cover.carryLine`): the paves accepted the vertex by its gap and
the edge's, and the checker holds an edge's end by both (Leo, 2026-11-28, audit B's B23:
a gap the paves accepted is carried as provenance, not measured again); refused
(`gap_too_large`) only past what two gaps hold. It is the one rule for how far a vertex
may lie off its edge's line: a map re-measuring every gap (`cover.coverBody`) takes it
too, with the edge's own gap counted, where it held each end by the vertex's gap alone and
refused such a result under any move, the identity included (the audit of 2026-12-06,
E3; OCCT's `ShapeFix_Edge::FixVertexTolerance` grows a tolerance, never refusing a valid
shape). Likewise the plane a group of faces the
paves found in one plane takes holds each of their points within the reach the paves
found them by, a vertex's tolerance and gap, a piece's line by its ends' larger gap
(`Provenance.representative`, B22). The bound on a gap is applied where the gap is
accepted (the weld, the pave, the cover) and never decided again later; a chain of
booleans on gapped results keeps its gaps bounded, each operation's gaps measured where
its result lies, never added to the operand's (the guard test of audit step D; OCCT's
tolerances grow with every operation that meets an edge again).

A switch over a curve, surface or pcurve kind names every kind in an arm, so a kind M5 or
M6 adds is a compile error at each site that must decide it, never handled as another
kind by a default arm (vcad's tessellator flattened its curved faces through one). The
`else` arms kept are listed with why in `ELSE_ARMS` (source_test.zig, "Kinds"): arms that
refuse every kind they were not written for (`not_implemented`).

The interner keeps the first record that is the same, by design: each lookup is one record
against those kept. Where sameness is over an extent it is one-sided (a kept line must hold
the new piece's ends, a kept plane the new face's corners, never the other way), so which of
two is asked first decides whether they are one, and a mirror, reversing loops, changes that
order. What a construction knows together it decides together, once, by the interner's set
calls (`Interner.lineSet`, `planeSet`; `spatial/intern_set.zig`, one rule for both), which a
builder makes before it asks (`Builder.decideLines`, `decidePlanes`; `line`,
`straight` and `facingPlane` then read the decisions): a sheet's straight pieces
(`sketch/boolean.straightLines`), an extrusion's caps' copies, uprights and sides, a
revolution's copies of its profile's lines at each split angle, a polyhedron's edges and
triangles, and a hull's faces, each asking once with all its corners (2026-12-09). Two items
are linked when either's own record holds the other (a line, `canonical.holdsPiece`:
`sameLine` without its key, which is measured from the first point asked, parallel within
the angle and both ends within the zone; a plane, parallel within the angle and every corner
within the zone), the links are joined into groups (as OCCT's
`BOPTools_AlgoTools::MakeVertex` makes one vertex of a connected group of vertices), and
each group's record is decided once with every member held: of the members' records that
hold the whole group the one nearest it (the least largest distance); two or more as near to
the rounding at the largest coordinate the tolerance takes (`canonical.tieToRounding`; lines
by `canonical.nearestLine`), not exactly one record, as every collinear or coplanar group of
members' records is, a tie no measure (planes one to rounding took the nearest member's until
2026-12-30, which the rounding named; a coplanar group's tie is told from its box and not by
every record measured over every corner, `PlaneKind.flat`, find sf, and a straight side's pieces
likewise from how far their ends lie off the longest one's line, `LineKind.flat`, find uv;
where corners lie off it by more, each plane's farthest is found through a tree of the
faces' boxes, `Corners`, find sg)
breaks, the record the tie names: the line through the group's two farthest ends, pairs
exactly as long at each side's middle, its way `canonical.unoriented` (site 32's rule, D28;
OCCT's `MergeSubSeq`; S16, the least member's before), the
middle plane (the tied normals summed the first's way, at the tied planes' mean height over
the corners' centroid, each summed correctly rounded; through the centroid itself until
2026-12-30, which corners lifted within the zone drew up to 0.4 zones from the plane the tied
faces share, and past the zone from a corner on the other side; D28's third exception), refused `at_tolerance` where it does not
hold the group; a group no member's record holds whole keeps each member's own, as OCCT
shares a curve or a surface only by construction. A link at the tolerance to rounding
between two groups, or a group's choice resting on a record that holds it only to rounding,
is refused `at_tolerance` (D27), as the weld set refuses a pair at the radius that ends in
two components. That refusal is the placement's band (the member's own comparison); the
tie rule's `largestBand` only says whether the choice rests on it, a record as near as the
nearest to that band joining the tie were it taken (owner: `intern_set`'s `decideGroup`;
two pieces, one's line holding the other's end at the zone exactly and 1e-8 farther than
the nearest's: the tie's line clearly inside the zone, the nearest's clearly outside it,
the inventory of 2026-12-16, item 4b). A set's records are kept as any other, and a later lookup of one at a time
finds them; a set asks no record kept before it, so an extrusion asks its caps first, one at
a time, as before (a strip swept askew, its rise 1.5 zones, had a side nearly in a cap's
plane, which the cap took asked after it). Asked a piece at a time, a notch's two edges on
y = 1, one end lifted half the zone, were one record in place (the far edge's line kept,
holding the near edge's ends) and two mirrored in x (the near edge's tilted line kept, 1.5
zones off the far edge's ends), and lifted the zone, refused in place and made mirrored;
extruded, 19 lines and 8 planes in place and 21 and 9 mirrored (2026-12-09). One at a time,
the first kept, stay: points (welded within the zone; a construction's points are its
input's, apart past the zone, or a primitive's own), circles (but a sweep's copies of its
sheet's, records of their own, `ownCircle`) and the curved surfaces (the same as a whole, no
extent to hold; but a revolution's sides, records of their own, `ownSurface`), planes of exact
geometry asking for no extent (a sketch's plane, an extrusion's and a revolution's caps), the
primitives' lines (none near another), and the hull's edges, a
follow-up: its loops are made face by face, after `straightThrough` has decided which
points they pass. Since the sets, no construction puts `canonical.sameLine`'s key or
`samePlane`'s origin at its band alone (the sets link by `holdsPiece` and `planeHolds`, and
the callers asking one at a time reach neither alone); both stay as plain D27 guards for a
caller to come (Leo, 2026-12-09), held by cases of their own (`geometry/canonical_test.zig`),
and every call is listed in `GUARD_CALLERS` (source_test.zig, "Guards"), so a new one fails
until a band case reaches the guard from it or shows it cannot.

### 5.2 Topology

Manifold B-Rep in the loop-edge-link ("half-edge") form that Stroud (S p.38, 44, App. A)
and Hoffmann both expect, with an explicit edge record, and a body that owns its arenas.

```
Vertex  { point: PointIndex, gap: f64, computed_at: f64 /* the size it was computed at, §6 */,
          coedge: CoedgeIndex /* one leaving it */, tag }
Edge    { curve: CurveRef, t0, t1: f64, start, end: VertexIndex, gap: f64,
          off_face: f64 /* how far its maker knows it lies off a face, §6 */,
          coedge: CoedgeIndex /* first of its two */, flags: {degenerate, seam, approx},
          regularity: {c0, g1, g2} /* how its two faces meet */, tag }
Coedge  { edge: EdgeIndex, same_sense: bool, partner: CoedgeIndex /* NULL on a sheet edge */,
          next, prev: CoedgeIndex, loop: LoopIndex, pcurve: PCurveRef /* NULL on planes */ }
Loop    { face: FaceIndex, first: CoedgeIndex, next_in_face: LoopIndex }   // first loop = outer
Face    { surface: SurfaceRef, same_sense: bool, first_loop: LoopIndex, shell: ShellIndex,
          next_in_shell: FaceIndex, uv_box: [2][2]f64, flags, tag, attribute: u32 }
Shell   { first_face: FaceIndex, next_in_body: ShellIndex, kind: {outer, void, sheet} }
Body    { tol: Tolerance, shells: first ShellIndex, arenas…, bbox cache }
```

```mermaid
flowchart LR
    subgraph topology ["Topology"]
        direction LR
        Body -- "shells" --> Shell
        Shell -- "first_face" --> Face
        Face -- "first_loop" --> Loop
        Loop -- "first" --> Coedge
        Coedge -- "next, prev, partner" --> Coedge
        Coedge -- "edge" --> Edge
        Edge -- "start, end" --> Vertex
    end
    subgraph geometry ["Geometry (§5.1)"]
        direction LR
        Surface[("Surface")]
        PCurve[("PCurve")]
        Curve[("Curve")]
        Point[("Point")]
    end
    Face -. "surface, same_sense" .-> Surface
    Coedge -. "pcurve" .-> PCurve
    Edge -. "curve, t0, t1" .-> Curve
    Vertex -. "point" .-> Point
```

The topology is records in the body's arenas, linked by typed indices. A solid arrow is
the way down from the body to a vertex; each record also holds the index back up (`Coedge.loop`, `Loop.face`, `Face.shell`) and across to its siblings
(`next_in_body`, `next_in_shell`, `next_in_face`), and an edge and a vertex each name one
coedge that uses them. A dotted arrow is the geometry an entity lies on. A face is bounded
by loops of coedges; each coedge is one face's use of an edge, and its `partner` is the
neighbouring face's use of the same edge, running the other way.

Orientation conventions (fixed once): a face's outward normal is the surface normal when
`same_sense`; the outer loop runs counter-clockwise seen from outside (face to the left of
each coedge), hole loops clockwise (BKOS p.30); a coedge with `same_sense` traverses its
edge from `t0` to `t1`; the two coedges of an edge are opposite (`partner.same_sense !=
same_sense`), which the checker enforces as the manifold condition.

A `Body` is a value: one outer shell, optional void shells, or one open sheet (a sketch
is a body of planar faces on `z = 0`; `Body.kind` is `solid` or `sheet`). A body with no
shells is the **empty body**, valid, with zero measures and an empty mesh: a union of
nothing, an intersection of disjoint parts, a difference that removes everything.
Operations take bodies by `const` reference and return a new body; inputs are never
touched (KupCAD's single-owner rule, and the opposite of SMLib's consuming booleans).
`Checkpoint` rolls back a body under construction.

`regularity` on an edge records how its two faces meet: `c0` (a real crease), `g1`
(tangent planes agree: a seam split, a fillet's boundary, a cylinder meeting its tangent
plane) or `g2`. Fillet chains (§7.8) follow `g1` edges; the viewer draws only `c0` edges
as feature lines; `simplify` never merges across `c0`. The two half-faces of a split
periodic surface carry the **same tag**, so a selection of "the cylindrical face" by name
finds both halves and a tag never distinguishes an artefact of D7.

Degenerate edges: a sphere's pole, a cone's apex and a revolved profile's point on the
axis are edges whose 3D curve is a point (`start == end`, `flags.degenerate`) but whose
pcurve is a UV segment, exactly OCCT's and SMLib's "degenerated edge". Its curve is a point all along, its ends within
`xsect` of each other and half its length too: by its ends alone a whole circle was one, and a cylinder
with no ends a solid. A vertex must sit
at every singular point of a curve (H p.195). Kill-edge refuses to remove a degenerate or
seam edge (S p.746).

Each entity carries a `tag` (§8): the operation and source entity it came from, copied on
split, unioned on merge, so KupCAD's `named`/`on_face` selections and future fillets can
find "the same face" after a parameter changes (S p.42, 262–270).

### 5.3 Euler operators

The spanning set plus Stroud's practical variants, each a pure topological core taking
coedge indices, with geometry assigned by the caller (S p.92, 722; "layered set"):
`mvfs/kvfs` (the only legal first operation), `mev` (spur, split-edge and split-vertex
forms), `mef`, `kef`, `kev`, `kemr` and its inverse `mekr`, `kfmrh/mfkrh` (a face becomes a
hole loop of another, raising genus or merging shells), `mvh/kvh` (isolated vertex loop),
`sliceEdge` (a two-edge face, for sections), `mergeVertices`, and the null operators
that only relink. After each, in Debug and tests, the structural checker runs; each
operator has an `op ∘ inverse = identity` property test. An operator that removes a loop
keeps a face's first loop its outer one: `mekr` joining the outer loop to a hole puts the
joined loop first (it left the next hole first when the outer loop went: the audit of
2026-12-06, E7).

The split-edge form splits the edge, not a use of it (as OCCT's `ShapeUpgrade_SplitCurve`
does): given either of its coedges, it gives each coedge the edge has a new half, after
the one along the edge and before the one against it, each when present; a sheet's
boundary edge has one coedge, which may run against it (every hole arc of a sheet, every
concave arc of its outer loop: the seam split of `revolve` crashed on one, audit E1,
2026-12-06). The new edge carries the old one's gap and the new vertex at least that, so
a gapped edge splits with its gaps still ordered (audit E6). Its inverse `kevJoin` takes
the coedge along the edge, so an edge with none (a lone coedge against it) is split but
not joined back.

### 5.4 Faces without periodicity (decision D7)

Periodic surfaces are covered by faces whose UV boxes do not wrap: a cylinder is two
half-faces split at `u = 0` and `u = π`, a sphere two hemispheres with degenerate pole
edges, a torus four quarter-faces. The alternative, one face per surface with a seam edge
used twice by the same face, is what OCCT, SMLib and Stroud do (S p.41) and is the source
of a disproportionate share of their defects (usd-brep `KNOWN_ISSUES.md` lists six
seam/pole mis-repairs; "the missing seam" is a healer stage). SolveSpace never has
periodic faces and never needs seam logic. The cost is a few more faces and a rule for
`simplify`: never merge two faces across an edge when the merge would make the face
periodic. STEP readers accept either form.

An end of an arc within the zone of its period's start is at the seam, and no vertex is made
there: an edge that short is none. One owner says so, `Tolerance.atSeam`, a length whatever the
radius; the sketches (`arcSpecs`), a turned profile's split (`insideArc`) and an extrusion of a
sheet read from outside (`splitAtSeams`) ask it. The range is kept as it is, and passes the
period by as much: an edge ends where its vertex is, never at the seam in its place. Cut
there, a D of radius 0.1 at 100 from the axis, its arc 0.9 zones past the seam, turned to 0.945
of its volume, valid to every rule (find sa, 2026-12-27). The checker's UV box rule allows
twice the zone past a domain's end, so that no end at the seam is refused by rounding: one
limit for both, 1e-5 rad, made or refused a profile's corner by its frame (find nk).

---

## 6. Tolerance and robustness

**One tolerance per body**, SMLib's scheme (usd-brep `SmTol.h`): `zone` is the radius of
every vertex's and edge's tolerant neighbourhood; `xsect = 2·zone` is the distance at
which two things are taken to meet and the least distance at which two points are
distinct; `approx = zone/2` bounds every approximation (pcurves, marched curves, NURBS
fallbacks); `angle = 1e-4` (as `1 − cos`) compares directions and never scales;
`param` is a relative parametric tolerance. `zone` comes from the host (KupCAD's
`tolerance`, 1e-5) or, when the host gives none, from the body's size by SMLib's decade
table (1e-5 for 1–100 mm, 1e-4 for 100–10 000, …). A boolean of two bodies uses the
larger `zone`.

Per-vertex and per-edge `gap` record how far a construction missed (an approximated curve's
deviation, a welded vertex's move). They are written by constructions and read by the
checker; nothing grows a tolerance silently to make a check pass (SMLib's 1.0.1 bug: an
edge given tolerance 16 broke the next boolean). A result whose gaps exceed `zone` is an
error with the entity and the measured value.

A gap is what passes the tolerance, and it widens what the next operation takes as touching. An
edge that lies off its face *within* the tolerance has no gap, and says so in a record of its
own, `Edge.off_face`: the whole distance, 0 where the edge was put on its faces. The checker
holds the edge to it (§9.1), and no operation decides anything by it. A map that is no similarity
measures it anew over the range the edge's ends have after the map (`transform.stretchRecords`,
find qm: by the range before, an edge leaning on its face was off it by more than its record). OCCT keeps one tolerance
for both (`BRepLib::SameParameter`, `CorrectCurveOnSurface` measure it, `BRepCheck` holds the
edge to it), and every later operation reaches as far as it; two fields keep a boolean from
reaching farther because a hull's face was a plane shared within the zone.

A vertex keeps the size of the numbers its point was computed from, `Vertex.computed_at`, 0 where
the point was given (find lp, 2026-12-31). A corner cut on a circle 1e4 off is off by 3e-12 and one
given on the same circle by its own coordinates' rounding, 1e-16, and nothing else of the body
tells them apart: read alike at the solid's size, a slice the zone under the first was made in 35
turns of the drawing and empty in 5; read alike at the circle's, a sound slice at the second was
refused (find le). The maker says it: a crossing takes the largest of its circles' reach, what its
lines' ends were computed at (`Body.computedOn`) and in a solid boolean its faces' corners
(`Filler.computedOn`); in a sketch and a section also how far its lines' ends reach
(`Overlay.computedOn`; a section's edges only as they lean, `Strand.crossedAt`), since the sheet's
lines are drawn anew between the ends they are cut to, where a solid boolean's keep the operand's
records, which say it themselves (D28, find pb; `check.computedAt`). An offset's end takes its
arc's reach or its corner's own. Whoever carries a corner on carries it: the welds, a vertex two
ways of merging are taken between and the paves' merged vertices the largest of those that meet, a
sweep and a hull as it was, a map times its factor or its largest stretch
(`Affine.largestStretch`). A crossing welded onto a corner leaves the corner its own. A vertex that
decides nothing (`topology/smooth.zig`) has 0. A slice reads each corner's height at it
(`Section.sideOf`), and it is part of the size a body or a map is read at (`check.extentOf`,
`Overlay.source_size`), and a 3D hull, an offset's corner (`Band.cornerSize`) and a sweep's
height and gap are read at (find lp's review), since the circle may be gone: hulled, the arc's chord a zone or two from a
box was one with it in some turns of the drawing and not in others. JSON writes it where it is not
0. A body drawn far out and moved back still says nothing of it.

Whoever makes the edge says how far when it takes the line or the surface. A line or a plane
that one edge or face alone has was made as that one asked, and says so whatever the record
turns out to be (`Builder.Chosen.shared`): a line 0, a plane how far the face's corners lie off
the plane asked for, 0 for three of them; so does every line off the axis that a revolution
turns (`Builder.sweptLines`). Where one record stands for several within the zone (a
hull's face over many corners, a line of several edges, a sheet's vertex beside its arc's
circle, one plane for the two caps near a half turn), the maker says how far each lies off the
record it chose (`Builder.Facing.off`, `sew.EdgeSpec.off`). The record is what was said, or what
the edge measures if that is less (`cover.Record.declared`). A boolean and `simplify` record
what the edge measures (`accepted`): they keep their operands' lines (D28) and have decided each
corner within the tolerance.

So the rule finds an edge that lies elsewhere than its maker said, and there are two faults it
cannot find. One is a record shared within the zone that was the wrong one to share, or lies
farther from its edges than it had to: what is said is measured off the record chosen, and only
the tolerance bounds it. The other is an edge a boolean or `simplify` leaves off its faces
within the tolerance, for whatever reason. Both are for an independent measure to find: a volume
or an area against the drawing.

Two choices are made for one edge that say nothing at all, being ties to rounding: which kept
line a turned generator takes, and which kept surface, or whether a side a hair from level is a
cylinder or a plane, or an arc's centre a hair off the axis on it. What they put the edge off its
face by adds up, so each has a share, a quarter of what the checker lets pass (`check.unsaid`):
together they stay within the half that needs no record. A choice past its share is made exact (a
side put level, an arc drawn anew about the axis, a record of the edge's own) or said (an arc
swept part of the zone across its own normal has a cylinder for its side, and its far rim says how
far off; so do the rims of a side between two arcs whose ends are level but for rounding, a
cylinder or a plane at their middle). A partial turn's caps pass the profile by a third, which has
no share: the rounding, where the model lies, of an axis taken as in the profile's plane
(`sweep.ontoAxis`).

A profile's side within the zone of level is put level (`sweep.levelProfile`), unless that brings
two features drawn farther apart than a solid's least within it, a corner and an edge or a line and
an arc's crown: what is drawn apart is swept apart, and the side stays oblique (`sweep.keepApart`).
A profile with two features drawn nearer than that is put level all the same, and refused where
its walls then are.

A map carries the record, times what it stretches. A distance is recorded from half the rounding
the checker lets pass unrecorded (`check.onFace`, `check.offUnrecorded`), so the other half is
left for what is made of the edge next, and a move measures the edge again where it was and
where it is (`cover.Record.moved`), so no number of moves adds up to a distance nothing records.

OCCT's invariant `gap(vertex) ≥ gap(edge)
≥ gap(face)` holds by construction: a vertex's ball encloses the ends of its edges' balls,
which enclose their faces' (`BRepLib::UpdateTolerances`). The part of an edge outside its
two vertex balls is its *shrunk range*; an edge whose shrunk range is shorter than `2·xsect`
cannot be split and is reported (`TooSmallEdge`) rather than cut (OCCT
`IntTools_ShrunkRange`). Lengths along an edge are measured on its line, the record its
pieces keep: a piece's range is its ends' feet on the line, which the checker measures, so
a pave outside an end's ball leaves a piece the checker takes (the segment between merged
ends leans off the line where a merge moved an end; find fm). A vertex is on an edge
within its reach and the edge's gap of that segment, or within its reach of the line
(`pave.Filler.onEdgeVerdict`, as a face's boundary is read by its edges' curves): a
boolean's result can hold an edge's line the intersection tolerance off its ends (a run
joined on one of its edges' lines), and a hull's corner 2.55e-5 from such an edge's
segment and 1.1e-5 from its line, off the edge, left a sliver of the hull's side 2.5e-5
tall that the edge's piece, on that line, crossed: a loop wound backwards (find gm,
2026-12-02). Each reading is taken once, by one function (`pave.Paves.edgeDistance`,
`pave.Paves.lineDistance`), which vertex–edge, an end's strip, a weld and the paves'
canary all read: two computations of one distance differ in their last bits, and at
D27's band edge one reads apart where the other reads at the tolerance, so a pair the
paves read apart is one the canary finds never asked. Vertex–edge took its own reading
(the foot on the line through the merged ends, measured from the edge's start): a
crossing 2e-5 + 5.69e-14 from a hull's edge, its foot as far from the edge's end, read
2.0000000056974443e-5 there, apart by a hair past the band (5.687e-14), and
2.00000000567524e-5 from the end nearer it, at the tolerance (find jh, 2026-12-11). OCCT
measures a vertex against an edge once too, by projecting it on the edge's curve
(`IntTools_Context::ComputeVE`). Two edges meet by the same two readings of each (`pave.Filler.crossingOf`):
the segments within the tolerance and both edges' gaps, a line and the other's segment
within the tolerance and that edge's gap, or the lines within the tolerance, any pairing
settling it (`canonical.either`; OCCT's `IntTools_EdgeEdge` meets the edges' curves); the
crossing is the segments' where they meet, else the nearest pairing's. Read by the
segments alone, a wedge's ridge at 0.3 rad to such an edge, 2.24e-5 from its segment and
1e-5 from its line, passed it while vertex–edge put the ridge's crossing of the edge's face
on it: three paves where the ridge met the edge once, an edge with four coedges (the edge
matrix's off-end family, 2026-12-02). An end's strip is read the same way
(`pave.Filler.stripAt`), both readings reaching round their ends: the segment to its end's
point (`incidence.segmentDistance`, within the reach and the edge's gap), the line to its
ends' feet, which no vertex holds; a point within reach of an end and not merged with the
end vertex (vertex–vertex decided that first) is on the edge at its end, not its end
vertex, and is refused (`edge_too_short`), whichever side of the end its foot falls (as
OCCT's tolerance tube closes round an edge's ends). The segment read as nothing past its
end left the end to vertex–vertex, whose reach is the end's gap where the edge's is the
larger of its two ends': a crossing 3.16e-5 beside an end with no gap (a reach of 3e-5),
the other end's gap 5e-6, its foot at that end exactly, was on the edge in place and
refused, and mirrored, its foot a rounding past the end, off it and the union made (find
ih, 2026-12-09); one decision, the edge's reach, read one way on both sides of the end.
Two edges are read the same way: each reading to its nearest points, clamped to its ends
(`incidence.segmentsNearest`: the least of the common perpendicular strictly inside both
and each end against the other, each point's foot read
from the other's end nearer it, `incidence.segmentFoot`, so neither the operands' order, an edge's direction nor a mirror rounds it. The perpendicular is found across
each segment in turn: how far the other is off its line, a short vector at each of the
other's ends, is linear between them, and one division says where it is least. Solved for
the two lines' parameters, each was rounded apart by ε over the lines' angle, and two
segments 1e6 long 1e-7 rad apart measured 270 zones more than they are, find od,
2026-12-27; the lines' parameters taken
wherever both fell on the segments read two nearly parallel edges overlapping 9.1e-3
apart, the symmetry audit's find D, 2026-12-10), so an edge passing beside another's end
within the two edges' reach meets it there, in the end's strip, and is refused. The lines' crossing past either
reading's end was read as no meeting whatever its gap: a wedge's edge square to a gapped
edge 2.25e-5 beside its end with no gap (vertex–edge's reach 2e-5, the two edges' 3e-5)
was refused with its nearest point at the end or a rounding before it, and made a
rounding past it in place, refused there 3e5 out (band_test's "beside another's end",
2026-12-09). Read as off the edge, a ridge's crossing of
a block's upright edge 3.2e-5 under the corner and 1.5e-5 from the end of the top edge's
line (1.8e-5 under the corner) left a sliver of the front that the top edge's piece, on
its line, crossed: a loop wound backwards (the same family). A result can hold such a
pair within one face that no decision misread: `simplify` joins a run on one of its edges'
lines that holds the run's own vertices (D28), and that line can pass a corner of the face
within reach that the paves read apart from every piece of the run. In find fo's chain a
difference joined a hull's face's edge on the line of a box's side (holding the run's end
on a top's side 3e-5 away, a reach of 4e-5) from a section piece the paves had drawn 5e-5
from the hull's apex, apart; the line passes the apex 2e-5 off, 5e-5 from the joined
edge's segment (2026-12-03). The paves never ask a vertex against its own operand's edges:
that is the operand precondition's, which reads a vertex against a straight edge as the
paves read a point on it, the segment between its vertices' points within the reach and
both gaps or its line between their feet within the reach and the vertex's gap, either
reading holding (`overlap.vertexNear` over `incidence.edgeLimits`, the limits of
`Decider.onEdgeOrLine`; Leo, 2026-12-22, find kz: read by the edge's curve over its
range alone while the tree boxed the edge by its vertices, a union's vertex 3.9e-14
inside its limit was refused `at_tolerance` in place and no pair moved 2e3 out; by the
segment alone, a corner 3.5e-5 from an edge's line was no pair where the paves put it
within a boolean's reach of both; one reading wherever it is asked: a vertex whose foot
lies off a face's inside reads the face's straight edges the same way (`overlap.straightNear`,
from `boundaryNear` as from the vertex–edge pairs), where read by their curves over their
ranges a corner 3.7e-5 from a line running past its vertex was a pair, find kz's review;
and each edge boxed by `bbox.edgeBounds`, its curve's range, its vertices and its line
between their feet, the one box of an edge the trees share with `face_edges`), and
the result, nearer than its minimum feature size before the join as after (5e-5 and 2e-5
against 8e-5), is refused by the next boolean (`below_feature_size`). So a vertex "on" an
edge is judged where the paves decide it (§9.1's canary), never on a made body.

**Two tiers of numeric decision** (RTCD ch. 11, BKOS ch. 2 and 9):
1. Combinatorial decisions in 2D — the order of edges around a vertex in the overlay,
   which side of an edge a point is, whether a flip is legal — use the exact adaptive
   predicates `orient2d` and `incircle` on `f64` coordinates. They never disagree with
   themselves, so a sweep cannot loop and an arrangement cannot be inconsistent.
2. Classification against 3D geometry — point on plane, coincident surfaces, welding —
   uses absolute tolerances in model units with "thick" surfaces (RTCD pp. 444–446),
   never relative epsilons as a general equality. Constructed points are welded at once
   so every later decision sees one coordinate per point (RTCD p. 474).

A tolerance is written as a number only in tolerance.zig, diagnostics.zig, canonical's
bands and math/; elsewhere an epsilon is a named constant at the top of its file with a
doc comment, and where topology is decided (the boolean, the intersectors, the checker,
the 2D kernel in sketch/) a named one too is listed with why it decides no distance
(source_test.zig, "Tolerances": the offset's `PARALLEL`, a denominator's guard; the
overlay's `SPAN_SLACK`, a broad-phase box's widening). A miter's tip is `v + δ(n1 + n2)/(1 + n1·n2)` (`offset.miterPoint`), rounded at the
corner's coordinates and the reach whatever the turn, asked only past the cusp and the
limit, which keep `1 + n1·n2` clear of 0; the two offset lines' crossing it replaced was off
by the coordinates' rounding over the turn's sine (the audit of 2026-12-07).
A denominator is guarded by its own rounding, D27's band at its terms' size, never by a
number under it: pave's `PARALLEL` (1e-20 on `|d|²|e|² − (d·e)²`) lay below that
difference's rounding, so edges 1e-10 to 1.2e-7 rad apart had crossing parameters of
rounding noise; `incidence.parallelLines` takes the cross product, whose square is the same
denominator without the cancellation, and calls lines parallel when it is zero to its
rounding (the audit of 2026-12-07), and no parameter is divided by it (find od). The source test reads the code with comments
and strings blanked, so an epsilon in a function's body, a local constant's included,
fails it (research/brepkit-booleans.md, idea 10).

**Incidence is decided once** (H p.81–82, 117): every face pair of a boolean is analysed
one time and the result posted to both bodies; the "mark A on B, then B on A" symmetric
design is not used because the two passes can disagree. Decisions test against surfaces
and input data, not against derived curves (S p.751). A minimum feature size is every
boolean's precondition on its operands: features that do not meet are more than
`2·(xsect + gaps)` apart (Hoffmann's `δ > 2ε` with ε the boolean's reach, `xsect` and the
vertices' gaps, not the zone; Hoffmann–Hopcroft–Karasick ask 3ε), else the operand is
refused before any interference is decided (`below_feature_size`, `pipeline.featureSize`
over `overlap.nearest`, D27's band about the limit, decided by the pair farthest inside
its own limit, which the gaps make each pair's: by the nearest pair, two pairs at one
distance, one at its limit to rounding and one a gap inside its own, were refused
`at_tolerance` or `below_feature_size` by the operand's numbering, the audit of order and
direction, 2026-12-10; Stroud p.466, as ACIS refuses a body
below its resolution; Leo, 2026-11-15, in place of refusals the paves added find by find
where the other operand reached such a pair, and costing about 3% of a boolean). Two
edges' distance there is their least over both segments: their common perpendicular
where it meets both inside them, else an end of one against the other
(`distance.segmentSegment`, the paves' one solve, `incidence.segmentsNearest`, each
foot by `incidence.segmentFoot`; OCCT's `Extrema_ExtCC` adds the trimmed curves' bounds to
the extrema of their lines). RTCD's solve with its clamp and recompute (§5.1.9) found a side's
least only from the side it started on, and for two edges parallel to rounding (its
denominator 0, the first's start taken) measured from whichever end the edge began at:
a union's edge sloping 2e-9 over the other's, 4.0001e-5 apart at the nearer end and
4.0002e-5 at the farther, at the minimum to rounding in place and apart mirrored (find
im, 2026-12-10). A body
may be nearer: an operation's result is one (the overlap rules warn, `features_near`, and
a boolean's report keeps its result's nearest pair), which the next boolean refuses
(research/consistent-tolerances.md; the two limits, a producer's at the overlap rules and
the boolean's at its operands, are kept on purpose, Leo 2026-12-22, §7.1). Such a result may also touch itself within the
tolerance away from where its features meet, which the assembly's topological pinch test
cannot see: the boolean runs the overlap rules on a result whose nearest pair is under
the minimum, refusing what they find (a difference kept a spike whose root was a
triangle 2·xsect a side, a wall thinner than the tolerance; the 10K session on d5d78c4b,
2026-11-19; Leo: gated on the nearest pair, so a result keeping the minimum costs
nothing more), or past it by no more than the rules' rounding at the two reaches it
adds (`overlap.refuseNear`, two of D27's bands at the body's size, `check.extentOf`: a point
the rules read within reach of two features to rounding lies between them; gated on the
plain comparison, a union's bottom face with two corners across a mouth 5e-10 past the
minimum, its middle the tolerance from both to rounding moved to 3e5, was made where
the rules on it refused it `at_tolerance`, and in place with the mouth a rounding past;
find hb, 2026-12-04). Where a face is folded back over one it shares corners with, which no
pair of its features shows (`overlap.foldsBack`, §7.1; finds nt and nx), the faces' rule runs
on that pair alone. A short edge `simplify` collapsed was such a pair too, its two ends,
gone with it: the collapse moves the edges at them by up to its length, which may lay an edge
within the tolerance of a face it was apart from, and the result's nearest pair no longer
shows it, so the rules run on a result simplify collapsed an edge in as well
(`simplify.Collapsed`; OCCT reports a sub-shape whose vertices' growth makes it interfere
with its own argument, `BOPAlgo_AlertAcquiredSelfIntersection`): a hull's edge 2e-5 and
1e-9 under a box's side, its ends on two of the box's edges that far from the box's
corners, past the end strips and within the collapse's margin, the pieces collapsed laid the
hull's edge in the side, and the difference was made pinched along it, now refused
`pinched` as hull − box is (find in, 2026-12-10).
A collapse joins corners and the edges between them too, so the assembly's pinch test is asked
again of such a result (`overlap.refusePinched`; two boxes held together by a strip of their
sides 2e-5 high, its short edges collapsed, were made one solid touching itself along a line,
2027-01-01). What the rules find there is refused as below
the feature size, not called invalid: a feature under the minimum may lie within the tolerance of every plane about
it, as a hull's tip a plate cut off, a tetrahedron as high as the tolerance, whose faces
all read coplanar, which no decision of the tolerance keeps apart (`overlap.nearRules`,
the sweeps' rule too, §7.1; a pinch stays `pinched`; the sessions on 3681979b, bd; Leo,
2026-11-19). One such pair the rules refuse themselves, wherever they read a body: a
vertex inside a face by its distance from the face's boundary whose foot on the face's
plane is within its reach of that boundary (`planar_faces.refuseFootAtBoundary`, the
measure the paves refuse an operand's vertex by, `planar_faces.footDistance`), whose
place by the face's loops hangs on where the foot falls: a hull's face crossing a
cavity's top edge 2.75e-5 straight under the cavity's corner, its foot at the corner's,
read outside the side in place and inside once moved whole, the two faces passing into
each other (`faces_intersect`; find ie, 2026-12-07). The paves' own
refusals below are what an operand
past the minimum can still bring about, the two operands together: properties of the pair
and its merged vertices (whose gaps reach up to the zone beyond the tolerance), kept in the
paves where that state lives (Leo, 2026-11-15: the precondition stays at `2·xsect`; at
`3·xsect` it would subsume them but refuse valid thin walls). Two faces
parallel within the angle that lie within the tolerance of each other over a part of their overlap
and past it over the rest are a hinge, not such a feature: the height of one plane over another is
least over the overlap at a corner of it, so there the two solids touch, and the strip's length
hangs on the slope alone. A rule against the strip (find ld's first proposal) would refuse every
solid resting on another by an edge a little off level, sound and an operand for the next
operation. Edges shorter than the checker's minimum are
collapsed by `simplify` at the end of a boolean (H p.117–118).

**Small pave blocks (decided design, Leo 2026-11-28; code waits for a find).** A pave
block shorter along its line than the checker's minimum (`check.shortest`) is decided
once, in the paves, where adjacency is first set, and "decided" means merged: its two ends
taken as one vertex whose gap grows to hold both, not a new refusal; `simplify` then keeps
only cleanup backed by records (as find br's rule), and `collapseShortEdges` /
`euler.kevMergeCopies` (find em) goes or stays as a guard that never fires (asserted or
counted). Two guards: within the tolerance is not transitive, so a merge is taken only when
the whole merged cluster stays within its bound (the merged ball within the zone, as
vertex–vertex and the weld bound it), else refused; and the faces about the block are
checked before the merge (no face may lose an edge into a degenerate loop, a three-edge
face becoming two). OCCT unites the vertices of a pave block too small to split into one
same-domain vertex whose tolerance grows to hold both (`BOPAlgo_PaveFiller`'s SD
vertices; `BOPAlgo_AlertTooSmallEdge` reports such an edge); with a tolerance that may
grow, that is always possible. The code is not moved (audit step D, 2026-11-28): no
failing case was found. Find in (2026-12-10) has two such blocks by the collapse's margin,
pieces 2e-5 + 1e-9 past the end strips (the tolerance, at this placement's band) and within
`largestBand` past the minimum; there the merge would refuse all three operations by the
first guard (the two corners 2.06e-5 apart, their ball past the zone), where the collapse
makes the union and the intersection sound and the difference reaches the overlap rules
(above), refused `pinched`: the code still waits. An intersection's point joins a merged vertex by the same
decision, the tolerance and both gaps (`pave.joinedVertex`, as an operand's vertex joins,
`mergedWith`): by the tolerance alone two edge–face crossings 2.71e-5 apart, each with a
gap of 9.4e-6, stayed two and left an edge of 1.96e-5 on a triangle no collapse could
take (find ht, 2026-12-05, the audit's A1). Both search the merged vertices' grid as far as
the decision reaches (`firstMerged`: the tolerance, the point's gap and the zone, a merged
vertex's largest gap, and that limit's band, `Decider.reachOf`), so the grid answers what a
scan of every merged vertex would: searched within the tolerance and one zone, two corners
whose gaps together passed a zone were merged or not as the grid's cells fell, a union made
or refused as both were moved along x (the audit of 2026-12-04, A1; the index-vs-scan
contract, `index_scan_test.zig`, runs the booleans with every index replaced by a scan and
compares). A grid query whose box is wider than a cell scans every item (`Grid.query`), as
brepkit's vertex index answers only queries within its cell. Every broad phase before a
banded decision (D27) reaches that decision's limit and its band, taken from the owner that
decides (`Decider.reachOf`, the overlay's `reachPast`, both `Comparison.distance`'s band),
never the limit alone: it may skip only what the comparison reads clearly apart. The
overlay's search for a vertex of one sheet near another's edge (`nearAcrossInputs`, twice
the zone) grew each edge's box by the limit exactly and skipped a triangle's tip a third
of a rounding past it, read apart and made in place, where moved 3e5 across the side the
comparison saw it and refused `at_tolerance` (2026-12-09). The overlay's sorted searches
(`cutPass`'s pairs and vertices, `nearAcrossInputs`) and the paves' sweep of
`sectionsApart` ask every pair under the reference scan, so the contract holds them too
(`index_scan_test.zig`, a vertex at the zone or twice it to rounding of another sheet's
side, swept and scanned). The `sectionsApart` sweep still stops at the tolerance alone: no
case is known where a pair within its band past it reaches that decision (`featureSize`
and the vertices' decisions at the same limit refuse every one tried first), so it waits
for one (Leo 2026-12-09). Tried: (1) a block's two ends are merged vertices the paves kept
apart, more than the tolerance and both gaps (`incidence.Decider.merged`), and a ball
holding both about their centre has a radius past half of that, past the zone, so the
first guard refuses every such merge: a merge in the paves is always the new refusal the
decision rules out, where the collapse, which keeps one end and grows its gap only to the
lines moved to it, makes some (the 10K session's find on 6007ab01, a hull's corner on a
box's edge 2e-5 from the box's corner, replayed made; the em family's shared edge
collapsed in both solids and refused `gap_too_large`, decided alike in every turn,
mirror, far move and order, but at the find itself, whose two ends tie to rounding, made,
collapsed into their middle since site 33's rule, 2026-12-02);
(2) audit B's B6: a block across its own edge needs two features of the other operand
within twice their reach, which the minimum feature size refuses before the paves but
through an edge whose ends carry gaps, and the gapped families (the matrix's gapped solid,
the gapped chain of audit step D) leave no short block the collapse decides differently
by order or move. The collapse stays the one deliberate exception (H p.117–118) until a
find shows it deciding against the paves. Where two faces of one operand come within the intersection
tolerance of each other away from where they meet (a merged vertex inside one, clear of
its boundary, within the tolerance of the other), no decision of the tolerance is
consistent, and a boolean refuses it (`below_feature_size`, the paves; the solids fuzzer's
draws at the tolerance, 2026-11-14). A merged vertex the paves put on an edge of a face is
on that face by that record, never by its height over the face's plane (`pave.faceVerdict`,
D28; OCCT fills a face's vertices on it from its edges' pave blocks): within its reach of
the edge it can lie past its reach of the plane where the edge lies off the plane within
its operand's tolerance. Measured, a wall's edge merged across a union's plate corner edge
and a hull's edge from that corner 4e-4 under it, 3.5e-4 off the hull's face's plane, was
on the plate's end and not the hull's face, and the two faces within reach of one vertex
away from where they meet went unrefused, while the face pairs, reading the record, cut
the wall's side, in one plane with the end, along the hull's face's section across the
end, which the end's imprint did not (`imprint_unmatched`, find gb, 2026-11-29). The weld's
check of a crossing's merged vertex against the face it crossed (`pave.beyondReach`) reads
`faceVerdict` too, never the plane again (the audit of 2026-12-14, O3-e). A merged vertex inside a face
is read against the face's boundary by its foot as any point is (`planar_faces.footVerdict`,
`in_face.boundaryVerdict`: a straight edge by the segment with the edge's gap, or the line),
not by the edges' curves alone: a foot 1.1 to 1.2 tolerances under an edge whose ends carry
half a zone was clear of it, the union made, where the face's own reading puts it on the
edge (the audit of 2026-12-14, O3-a's question for the foot); in a boolean through the edges'
merged ends, as the paves read them (`pave.Paves.boundaryOf`, the audit of 2026-12-18, A2).
Outside the face by its loops with its foot on their image to rounding
(`in_face.onLoopsToRounding`, `canonical.tieToRounding` of a straight edge's segment between
its vertices' points), within reach of the plane, a merged vertex is read inside (the rules that read a body take any point so,
where one face's edge passes straight over the other's: `planar_faces.tiedInside`, find qm), and refused
where its foot is within reach of the boundary (`pave.Filler.clearOnFace`; Leo, 2026-12-19): a
vertex on a wall standing on a face's edge, within reach of the face's plane and beyond reach
of the edge, has its foot on the edge's chord, and the loops' parity there is a tie that a
rigid move reads either way (a box's top edge crossing a hull's wall 2.0002e-5 over a union's
bottom edge, 1.5e-20 inside the chord in place and refused, 6e-16 outside turned a half about
z and made; find ku). Its nearest point of the face, a closed set, is on the boundary within
the plane's reach of it. A point's distance from a segment in
a plane has one reading too, `incidence.segmentDistance2` (from the end nearer the point,
as `segmentDistance` in 3D since find A): `pave`'s gaps in a plane (`pointGap`,
`hingedGap`), a sketch's runs (`onPieces`), the overlap rules' clearance, the sketch query
and the tessellator; measured from the first end given or the lesser by x, three in four
random points 2e-5 off a segment changed in their last bits reversed or mirrored (O3-b).
An edge's line on a plane has one reading, `incidence.Decider.lineOnPlane`: its height at
its feet at the piece's two merged ends, within the tolerance and the ends' larger gap
(`edgeGap`), banded (D27), for the paves' run of a face's boundary on another face
(`runOnPlane`), a line made at a tie (`pipeline.Provenance.madeHolds`), a run's line over
its edges' faces (`simplify.lineHolds`) and a coplanar group's kept pieces against its
planes (`Provenance.facePoints`' feet, read by `Decider.heightOnPlane` as `lineOnPlane`
reads them, in `representative` and `middleHolds`); the result's edge gap then covers the
height (`cover.coverEdge`) and the checker holds it (`edge_off_surface`). Read by three
stages each its own way, by the operand edge's own gap in the paves and simplify, an edge
with no gap between ends carrying gaps was refused `below_feature_size` where a line made
at a tie between those ends held and the result passed the checker (the audit of
2026-12-14, S4 and O3-d; Leo, 2026-12-18: merged end gaps that cover the ends on the plane
cover a line through them, reversing the refusal of find bx of 2026-11-24). The group's
planes read the same feet but banded at the point and the plane's origin, not the
operands' scale: in a model near the origin within a large one, `middleHolds` could take a
middle plane on its own narrow band that `madeHolds` then refused a line made at it for,
`at_tolerance`, at the wider (the review of O3-d); a group's points against its planes are
banded at the operands' scale now (`representative`, `middleHolds`).
The overlay's own `segmentDistance2` is left to the overlay's audit. A face of the other operand probes the same way where
no vertex does (research/consistent-tolerances.md, Segal and Séquin's restrictions R1 and
R3): two faces of one operand both in a face's plane must be in one plane or share an edge
(a wall 1.5 tolerances thick with a face inside it), and the pieces one operand leaves on a
face must keep the tolerance apart in its plane away from where the paves joined them (a flat
tetrahedron's opposite edges both in the face's plane, crossing there); both refused
`below_feature_size`. A piece left on a face keeps the tolerance from the face's own
boundary too, in its plane, other than where the paves joined them (`pave.sectionsApart`,
the one rule for what is laid in a face; two sharing one merged vertex measured by their
other ends; a point's distance to a piece measured from the piece's lesser end, so the
same two pieces measure the same to the last bit whichever operand comes first, which
D27's band needs at its edge: measured from the ends in the order the operands gave
them, a hull's block and another's section 2e-5 and a hair apart measured either side of
it, made one way round and refused the other, find co, 2026-11-22; in space too, a ring
vertex's distance from a piece in `alongBoundary` and a piece's middle in `sectionOf` and
`blocksInside`, the audit of 2026-12-06, A5; and every segment reading of a vertex on an
edge, `incidence.segmentDistance` from the end nearer the vertex, `incidence.segmentFoot`,
so an edge built the other way round, mirrored or turned reads alike, H3 and find A): the paves decide a vertex against an edge's line in space, and the imprint's
overlay cuts the edge between its merged vertices' points in the plane, up to their reach
off that line. A hull's edge laid in a box's bottom along the bottom's edge at 1e-6 rad,
its first corner 1.965e-5 from that edge, on it, its second 2.06e-5 from the edge's line,
off it, lay 7.3e-6 from the edge's piece between the first corner and the box's, and the
overlay welded it on (`imprint_unmatched`, every operation either way round; the
sessions on ab354a0a, bf). The face's own pieces are held apart so too where one ends at a
pave the boolean made, not at the operand's own vertex: a crossing paved on a hull's edge
3.3e-5 from a corner of 24.6°, 1.88e-5 off the face's plane, was off the corner's other
edge in space and 8.9e-6 from it in the plane, where the overlay cut that edge (find ek,
2026-11-27). So are two of the pieces left on a face hinged at one merged vertex, by their
other ends: `featureSize` holds that end apart from the other operand's faces in space,
and the face's plane drops the distance off it. A hull's face crossing a box's bottom at
76° midway between the bottom's front edge and a corner of the bottom 4e-5 from it,
1.94e-5 from each, had its sections with the bottom run from the edge's paves through the
corner, and the edge's piece between those paves lay in it too: the corner was 3.07e-5
from that piece in space, past its reach, and 9.7e-6 in the face's plane, where the
overlay welded it on, while the bottom kept the sliver between them, within the tolerance
of the face all over, no twin of anything and read by nothing (`unclassified`, find ir,
2026-12-10; Segal and Séquin's R3: two features meeting a face whose projections onto it
align must align themselves). A face within the tolerance of two faces of the other
operand at one point, the three parallel within the angular tolerance and the two facing
apart, is not refused for it. It was, from the nightly of 2026-11-14 (a flat
tetrahedron's face 3.8e-5 rad off a plate 2.5e-5 thick, the operands' order choosing the
result) and find ag (2026-11-16, a hull's top along a flat tetrahedron 2.1 tolerances
thick, `unclassified`), until find qy (2026-12-30): a box's side through the tip of a
star's point is within the tolerance of both its sides whatever their angle, over the
tolerance divided by its sine, and the rule refused it at 0.0141 rad and not at 0.0142,
for a notch as for a point. No reader changes at that angle: the order of the faces about an
edge where the two solids touch takes a knife's two sides, and a crack's, as the solid has them
(`about_edge.pair`; until 2027-01-01 the assembly had a rule of its own within the angle, and the
review of 2026-12-30 found a hull's edge 5e-5 long along a wedge's edge through its tip,
`NotValid`). A
feature thinner than twice the tolerance where its faces do not meet is the operand
precondition's (the nightly's plate); a merged vertex within reach of two such faces
that meet nowhere near it is `pave.featureSize`'s; and a cut that leaves a band of an
operand thinner than the tolerance on its own is refused by what it leaves
(`pipeline.refuseLyingOnOwn`, find ag). A face crossing a thin feature steeply reaches
both sides too, along sections the paves keep apart: made. An edge near two faces facing
apart is no fault of its own either: until find sd (2026-12-30) a pave block within
reach of two faces of one shell of the other operand, parallel within the angular
tolerance and facing apart, was refused past that reach of where they meet (find av,
2026-11-18: a hull's edge through a flat tetrahedron 2.1 tolerances thick, the union
pinched). It asked how far two faces reach together, not whether anything lies between
them: two faces of a solid in one plane that share a corner alone, facing apart, have
nothing between them, and an edge square to them through the corner is near both for the
reach exactly, refused `at_tolerance` or not by its last bits. OCCT asks no such
question: each pair of an edge and a face, and each section, is decided by itself
(`BOPAlgo_PaveFiller`), as here. What the rule caught is held by the owners of its
parts:
a feature of one operand thinner than twice the tolerance by the operand precondition, a
merged vertex near two features by `pave.featureSize`, a piece's side by its corners
(`classify`, finds bl, ci and ew), and a result that touches itself by the closing
overlap rules. Two faces of the two operands parallel
within the angular tolerance and not in one plane meet along the line of the merged
vertices both hold (their planes have no line of their own), which they do only within the
tolerance of each other there (`pave.hingedWithin`, the difference of each vertex's heights
over the two planes against the intersection tolerance alone, its sign, which decides whether
the planes cross along the line, past `canonical.largestBand` wherever the model lies (the
audit of 2026-12-06, A3), as the faces' corners are
held to it; the vertex's own gap is no part of a gap between planes, and with it a box's
bottom 2.1e-4 over a slab's top, a tolerance of 2e-4, hinged on the top's lifted edge at two
crossings of gap 1.5e-5): a merged vertex is on a face within its reach of
the face's plane, and a corner of a boolean's result lies as far off its own face's (D28),
so a line can be within the tolerance of two parallel planes that are not within it of each
other, an edge of one face on the other face and the faces apart all along it. No side of
the one plane is the other's there: read from the turn between them, noise, a slab's top
2.5e-4 under a plate's bottom (a tolerance of 2e-4, its edge 1.8e-4 over its own plane and
7e-5 under the bottom's, 2.7e-7 rad off parallel) was put inside the plate
(`unclassified`), and left to a ray, the four faces about the edge were ordered by the same
turn (`edge_coedge_count`), or the two solids were made, touching along the edge, where the
noise fell the other way: a result any later boolean refuses as an operand, its two faces
nearer than the minimum feature size. Refused `below_feature_size` (the locus session on
8a0a4a2c, 2026-11-20, bn). An operand built at a finer tolerance than the boolean takes (the
larger of the two, §6) must be valid at the boolean's, or the result is not
(`mixed_tolerance`).

**Determinism**: every module sets `@setFloatMode(.strict)`; no fused multiply-add in
anything that decides topology; transcendental functions (`sin`, `cos`, `atan2`) appear
only in constructions, whose results are welded; every loop iterates arena indices, never
hash-map order; parallel work is merged in index order. A test builds each example twice
and with `Parallel` serial and threaded and compares the serialized bodies byte for byte
(as KupCAD's `determinism_test.zig` does for Manifold).

Arcs in the 2D overlay are where the exact tier is thinnest (an arc–arc or line–arc
intersection is irrational). Arc endpoints and intersection points are constructed,
welded and then treated as exact vertices; the order of half-edges about a vertex is
decided by one predicate between two curves alone, the exact `orient2d` on
points sampled up to a hundred zones along each (`orderAbout`: counter-clockwise, clockwise, or
along one line the same way or the opposite ways), and the curves are sorted by it
cyclically (`sortAbout`, CGAL's `Is_between_cw_2` as a sort): a reference curve splits
the others into those counter-clockwise of it, those leaving the opposite way to an eighth
turn and those clockwise of it, and each part is sorted by the predicate between its
own members. No axis is read. A half test by the x axis, decided by readings of its own,
put curves in halves their pairwise order did not, and each fix taught it one more case
(ga, hy, the audit of 2026-12-06's D1 and D2, jf); the audit of 2026-12-14 (D1-1, O1-a)
replaced it, and 17 of 20,000 random stars of lines and arcs leaving a vertex nearly along
one line were ordered otherwise in some frame turned by 24ths or mirrored. Any reference
sorts true readings to the one true order (they are sides of points about one circle, and
the sort compares no two near a half turn apart), and the first whose order
holds is taken: from every curve, the
others along the list run counter-clockwise of it first and clockwise of it after. That is
checked from each curve, and where it fails no cyclic order holds every pair's reading
(curves within the zone of each other near the vertex, read apart farther along by one
pair and not another), so the order taken would be the input's: refused `AtTolerance`
(D27), as the welder refuses points no one vertex holds. The check refuses contradictions
and proves nothing more: two orders or more pass it at 2 to 6 sound vertices in a hundred
(lines at 0, 60 and 210 degrees), so what is taken is right by the readings and the sort.
The readings are true of curves that meet nowhere but at the vertex, which is the cuts' to see
to: a piece whose welded end lies on the other side of a neighbour from its circle crosses it
one to three zones from the vertex, and no order is then the true one (all 14 falsely ordered of
328,000 random stars, 2026-12-25). One side rests on measure and not on proof: two curves
across each other by no more than a piece's chord strays from its circle, under three zones
from the vertex, are told by the chord; of 72,000 random stars of such pieces, none so
crossed, no order came out false.
The same stars give one order in every frame and from every first curve, or are refused in every frame (68 of the 20,000 then;
`overlay_test.zig`). An arc is read on its stored circle throughout (D26): its samples
lie on it from the angle of the vertex about it, as the cuts, the side of an end
(`endSide`) and the tangents (`turnAt`) read it; sampled on the circle through its welded
ends instead, the order and the cuts disagreed where the two circles crossed between the
ends (cb, eb, jf; D1-2). A piece within the zone of its chord is read as that chord, a
line to its far end: the welding put its ends up to the zone off its circle, so within the
zone the circle says nothing of the way the piece leaves, while its far end, another
vertex, does. Whether it is within the zone of its chord is the lens merge's equality of
two curves between the same ends (`oneToZone`, its one owner: bulges across the chord the
zone apart at most, the zone apart to rounding
`at_tolerance`). An arc's bulge is its own shape's, between its ends' feet on its circle
(`Overlay.bulge`, `r·(1 − cos(turn/2))`), one smooth measure from nothing to the whole circle's
width: an arc past a half turn had none and was apart from every other curve, so arcs drawn as
half a turn were one or two by their ends' last bits (find oh, 2026-12-29). The half turn is asked
only where a reading must change there: the farthest an arc goes from its vertex (`comesBack`),
whether an arc closes on one vertex (`closesRound`) and whether a piece turned back is its chord
(`piece`). All three ask `halfTurnsTo`, to which an arc within its coordinates' rounding of it is
half a turn. Half the welded ends' distance as the circle's chord is far
off near a half turn (0.66 zones for 2.32, find mb, 2026-12-25), and the centre's distance to
the welded chord counts the welding's move as the arc's bow. An arc bowing over the zone by it
has its middle farther than the zone from its vertex, wherever the welding put that, so what is
read on its circle is read past what the welding moved. An arc whose circle lies within the
zone of one of its ends all round is at that vertex to the welding, all but its other end, and is
read as the line between them (`chordOf`). A piece at that rounding is read both ways, on its circle and as its chord,
and the vertex refused only where the two orders differ (`sortAbout`): refused outright,
pieces whose bulge was within 0.4% of the zone 2e6 out failed the hull's family of finds
ix to jb. Two pieces read as chords to one end, each within the zone of it, are a lens the
merge kept apart (their bulges more than the zone apart), the one bowing further left
further round (`orderAbout`): read as one chord they were ordered by their index, a map of
genus one (two circles crossing 7.2e-3 apart, a lens 1.4e-5 thick, a smoke session on kc's
fix's first commit). A piece is read as its chord by one builder (`asChord`), with its
bulge, both where it is within the zone and in `sortAbout`'s second reading: built there
without it, two pieces of a lens bowing the zone to rounding either side tied as chords
and took the order they were given in, refused or made as the inputs came (the review of
kc's fix). The map's order and the nesting's ray at a shared vertex read a piece at one
size, the overlay's (`pieceSize`, `Overlay.sizeAt`): the ray read it at its own
coordinates', where a section's `source_size` is larger. Two pieces 1.3 zones long, each to a vertex on the other's
circle, left their own circles' tangents 44° the other way round from their ends, a map of
genus one (2026-11-21, the locus target's overlay, cb); gated by the piece's middle within
the zone of its vertex, which cb's fix was, pieces 2.05 zones long of the same class (three
curves crossing pairwise, the crossings a zone or two apart, each within the zone of the
third curve and cutting it) left their tangents 0.44 rad the wrong way round, Euler's count
0 for two components (find kc, a session on 69e5705e). Two arcs tangent at a vertex, of
radii 0.5 to 50, their pieces within the zone of their chords or past it, read either way
round, are one map in every frame (`fuzz_finds_test.zig`, find kc's fix). A tie between
two pieces at a vertex is not settled by their ends alone: read by the ends against each
other and by the samples against the other curves there, the pieces' order with their
opposite continuations was a consistent cyclic order of genus one in place and refused 3e5
out (kc's first attempt, `endSide`). The nesting's ray reads a piece as the order does,
as its chord within the zone of it (`readAsChord`, by `oneToZone`; at the zone to rounding
both ways, the hole refused `at_tolerance` only where the two readings put it in another
face, `ReadingsDiffer`, as `sortAbout` refuses by the outcome: compared by the cycle each
ray met first, a hole whose ray met another hole of the same face read on the circle and
that face read as a chord was refused, one face either way, the review of ke's fix): read on its stored circle, a piece whose welded end lay half a
zone off it crossed a hole's ray west of the cycle's leftmost vertex where its chord and
the order about its ends put it east, a component's outer boundary nested in a sliver
face of its own and every face labelled 0 (find ke's family: the band of an arc touched
outside by a round join's pie, turned 11π/12 or 13π/12, older than kc). Find ke itself (a
locus session on 69e5705e, an offset 2e-5 round, refused `edge_too_short` reordered and
made as given) is kc's class and fixed by kc's rule at its owner (`oneToZone`, read by
`leavingAt`): a join's pie touching outside the band of an arc through its corner, its
far end 0.986 zones off the band's circle cutting it, and from the vertex where its other
end and the band's welded the band's piece (2.3 zones, ending a zone above its circle) and
the pie's were read on their circles, the other way round from their ends, a map of genus
one labelled by the inputs' order (not a vertex left uncut: the pieces cross nowhere read
as their chords). Two samples within their own rounding of one line through the
vertex, leaving it one way or the opposite ways, are taken farther along first, as two
within the zone are (below): a shallow arc leaves its chord on the side it bows to and bends back towards it,
so under its sample's rounding its bend tells the wrong side, and a cap of radius 5e5 or
more, a few zones high, was ordered inside out about its ends and swallowed a box beside
it in a union (find lh, 2026-12-24); read straight on from the rest of a longer side its
chord lies on, it left the side's end with no one order, refused. Two curves are
read at one distance from the vertex, a hundred zones, or as far as the nearer goes or an
arc's radius where that is less: two leaving one way cross nowhere but at the vertex (a crossing is a
vertex), so they stand the same way round on every circle about it that both reach, and
nothing between two samples can turn them. Read each at its own first sample, an arc was
read past the end of a line 59 zones long, where it had bent under the line's direction,
and the union of two sheets came back empty (find ls, 2026-12-25). The side of any other
pair changes with that distance, a tight arc turning up to a quarter turn within a hundred
zones: every pair about a vertex is therefore parted, into those leaving one way, the
opposite ways or across, at one distance they all reach, where the curves are points about
one circle and their sides one order's, and only two leaving one way there are told
farther along (`readingOf`; each pair told at its own distance, two orders held every
reading and the union of two sheets was empty, find lz, 2026-12-25). An arc past a half
turn is asked by its circle's far side, the farthest it goes; where that is within the zone
of the other the samples' side is taken, and the vertex is refused only where the other is
read as its chord and its circle says the other side. Two pieces of one stored circle running
one way have no point that tells them apart: the shorter, by the exact turn of the ends' feet
about the centre, turns off the circle at its end, which is more than the zone off it (the cuts
had made it a vertex of the longer otherwise), and the side it turns to is the order
(`sharedCircleReading`; ordered by their places in the list, a difference took the other sheet's area in
some frames, find mf, 2026-12-25). Two curves nothing tells apart are refused `at_tolerance`.
Farther along is nearer than twice
the last distance where either curve's direction would turn more than an eighth turn, so
that two an eighth turn apart are three eighths apart at most at the next, never past a
half turn. A piece read as its
chord has parted from another only by more than its circle may stray from the chord, and
the side of an end is taken against that circle: first of an end the other curve runs beside,
its foot within the other's turn and no farther from the vertex than the other goes by more
than the welding moved the two ends (`runsBeside`), then of the end nearer the vertex. Two leaving the opposite ways, to an
eighth turn, have no such order, and the side between them binds nothing: the cyclic order
is held to every other pair's side (`sortAbout`). (While
the sides near a half turn were held too, a false one among three was not seen, three
definite sides always being some cyclic order, and a union lost an operand, find lh's
second review; a side taken only where no nearer sample was told the other refused triples
that have an order and falsely ordered one in 1.5 million. The eighth turn keeps clear of
the right angle, where a square join's sides stand.)
Within it as far as the
shorter reaches, two leaving one way are tangent to that rounding, and the one bending
further left
is further round (a line bends none, an arc `1/r` to its side, radii compared exactly;
two arcs of one radius about different centres by their tangents, the exact turn of the
centres about the vertex, `tangentOrder`: round joins of radius 1.5 about corners 7.1e-5
apart crossed at 4.7e-5 rad, and moved 3.6e6 out read as one curve, find ey, 2026-11-28;
the bend a reach along, `s²/2r`, is under the rounding of a sample at the arc's
coordinates for large radii or far out: the audit of 2026-11-22, kind 6). Two samples
within the zone of each other's line through the vertex have not parted: the welding
moved the pieces' ends up to the zone, so both are taken twice as far along, as far as the
shorter reaches, until they part (`Leaving.at`; OCCT's wire splitter refines near
angles by points farther along the edges, `RefineAngles`; ds, 2026-11-26). Two not parted
as far as the shorter reaches are told by the shorter's far end against the longer as the
cuts read it, by the exact side where the end lies past the zone of it (`endSide`; within
the zone the cuts read it as on the longer, and the samples decide): two circles tangent
outside moved 2e6 out, the shorter's piece ending 1.5e-5 outside the longer's circle and
so cut nowhere on it, were walked as a map of genus one where the samples decided (Leo,
2026-11-27: the stored circle is the one notion of where a piece runs; eb). The offset's
corners at a pinch sort by the same `sortAbout`, and a cusp (a corner whose tangents are
opposite within the angular tolerance) reads the same predicate (`turnAt`; any other corner
turns as its tangents do, as the sweeps either side of it run; a cusp whose curves never part
by the zone is refused, `at_tolerance`); the nesting's ray reads two segments that share a vertex
by it too (`orderAtSharedVertex`), the lists having no east to start from. A crossing
of two curves that share a vertex is that
vertex's own meeting only where they never part by more than the rounding between the two
(`sameMeeting`), an arc's stretch measured along its stored circle from that circle's
points at its ends, not from the welded vertices: a disc inside a circle, crossing it by
1e-7 where both were split, their split points welded onto the larger circle, had its
crossings 3.5e-4 either side taken for the vertex's own in place and cut turned a quarter,
a pinch one way and two cusps the other (find fi's family, 2026-11-29). A vertex of one
curve on the other, a T-junction the cuts make a vertex of both, is their meeting alike
(the 3D edges' rule, a pave in common), a line's stretch measured from the vertex's foot on
it: a segment's arc ending on another sheet's side, tangent to it there, moved 3.6e6 out
crossed the line by 5.6e-11 at its end and again 3.55e-5 on, the stretch between merged,
and the union's touch became a cusp and a corner turning in, its miter grown 1.5 gone, 0.27
of area (find fs, 2026-11-29). And nesting by
the exact ray rule. An end of a segment is on another segment's line by one measure, its
exact turn over the segment's length against the zone, at the zone to rounding refused
(`at_tolerance`, `onLine`), whether the question is a crossing or a cut: measured by the
turn for the one and by the foot for the other, an offset's bevel at a 60° corner, its end
`delta·cos 60°`, the zone, from the other leg, was neither, and the result differed in
place and moved (the audit of 2026-11-22, kind 6). A vertex is on an arc by its distance
from the arc's circle against the zone alike, at the zone to rounding refused (`onCircle`):
by the plain comparison a triangle's tip 1e-11 of a zone inside a disc's circle was cut
onto it in place and, a rounding past the zone 1e3 out, a vertex near the circle refused
below the feature size (the audit of tolerance semantics, 2026-12-10). An end at the zone
to rounding is refused only where a cut or a crossing hangs on it: inside the other
segment's span or the arc's, or where the exact turns put a crossing. Two edges between
one pair of vertices are one edge by their bulges over the chord within the zone alike, a
pair at it to rounding refused where the edges merged hang on it, and the two arcs of one
circle never, whatever lies between them (`goesRound`): merged, a disc a zone or so across was
nothing (`withinZone`, by `oneToZone`, the equality a piece is read as its chord by too): by the
plain comparison a square's top and a disc dipping the zone under it were one edge in
place and a lens of 6e-8 3e5 out (the same audit). Pieces merged keep one
piece's own circle, the one nearest the mean of theirs, where it is within the zone of
both vertices and of every piece, at the vertices and as far as they bow between them
(`keptCircle`): so all the pieces the same curves part into are on their circles by the
bits, and the map has no circle the welding of the circles did not see. Of two as near the
mean it is the smaller, of two of one radius the one bowing farther out, each tie taken to
rounding (`Candidate.before`), so no frame picks. Drawn through each piece's own two
vertices, the pieces of three copies of a rounding had circles within the zone of each
other and not all of one, and the sheet made was refused by the next step; on the mean of
their circles, so were an offset's round joins a zone apart; and kept where they were
within the zone of the pieces' mean bulge alone, a piece was 1.4 zones from the arc kept.
Elsewhere, the zone to rounding included, they are on the circle of the piece whose bulge is
nearest the middle of the least and the greatest (`middleMember`), and refused where one's bulge
is not within the zone of its. So a merged edge is always on a circle one of its pieces has, or
is the line: the arc of their mean bulge was on one no decision before had seen, the sheet
changed or was refused when it was given to the next step, and the scale guard could refuse a
circle neither sketch had (find rh; the audit of 2026-12-30). It is the line where the middle is
no bulge, two bowing alike to the two sides being each other's mirror image, and where the arc
bows by no more than a circle of its radius rounds, wherever the sketch lies
(`bowsPastRounding`): two pieces a zone long that bow by nothing were an arc of radius 1e9, all
measured against it rounding by nearly the zone (find mb's lenses). Every band the overlay takes is the rounding of the
coordinates its points came from: a face flattened into its frame keeps its model
coordinates' size (`Overlay.source_size`, `planar_faces.flatInto`, for the overlap rules'
coplanar faces and the boolean's imprint), which its coordinates in the frame, small near
the frame's origin, understate; two faces in one plane overlaid in the frame of the first
by index, a corner the zone from the other's edge to 2.84e-14, were at the tolerance at
one frame's band (2.84e-14) and apart at the other's (1.42e-14), a union refused one way
round and made the other (find fj, 2026-11-29); a plane section's pieces keep the solid's
coordinates' size, the height among them (`slice`, which drops z: a keel's two crossings
the zone and 1e-12 apart, 3.6e6 up the z axis, were welded at their (x, y)'s band, the
section empty, where in place they were kept, `edge_too_short`; the class-A sweep of D27's
bands, 2026-11-29). Points within the zone of each other are welded as a set, never onto
the one that came first (`spatial/weld_set.zig`; the audit of 2026-12-07, W2, W5; Leo
2026-12-07): joined through any two within the zone into components, each component one
vertex at the centre of the smallest circle holding its points, as OCCT's
`BOPAlgo_PaveFiller::PerformVV` places one (`BOPTools_AlgoTools::MakeVertex`, the smallest
ball holding the vertices) and Segal's merged vertex is the smallest sphere holding its
parents (research/consistent-tolerances.md); not their centroid, which weighs a point by
how many of the component's points lie on it: an arc's moved end and a bevel's end, one
point computed two ways, 2e-17 apart at (5, 0) and the same bits 2e5 out, welded with a
side's offset end 7.6e-6 away stood a third of the way to it in place and halfway moved,
the 3.8e-5 edge after it turned 0.03 rad, and grown 1.5 with bevels the sheet was 2.6e-3
larger moved (the 2D chain fuzzer's find ij, 2026-12-09; welded circles likewise take the
middle of their radii, `weldCircles`). Components standing within the zone of each other
once placed are joined in turn; a component whose points are not all within the zone of
where it stands is refused
`below_feature_size` (Leo's rule for sub-zone clusters: refuse, never chain-merge). The
inputs' ends are welded once all are in (`weldInputs`, at the final `source_size`); each pass's crossings are welded after the broad phase (`weldCrossings`),
the vertices already made fixed, never moved (OCCT's `TreatNewVertices` welds only the new
ones): a crossing takes the nearest within the zone of it (two as near to rounding
refused `below_feature_size`), and the crossings near none weld among themselves at their
centroid (Leo 2026-12-07: refusing a crossing within the zone of two vertices refused find
ig's bevel cluster outright). Kept at the first input's point, a square's corner and a
tab's 0.67 zones from it welded onto whichever sheet came first, the tab's edge of 4.6 zones turned 7°, and
the union grown 1.5 with bevels differed by 0.013 with the operands' order (W2); two pairs'
touches 0.5 zones apart welded onto the pair the broad phase met first, by the boxes' least
x, which a mirror reverses, and the map had two vertices more one way (W5). Two points the zone apart
to rounding are refused (`at_tolerance`) unless the set joins them anyway, as the paves
refuse a merged vertex at its reach (`firstMerged`): which of two points stood for both
followed the order they came in, two boxes' sides in one plane, corners the zone less
5.6e-14 apart, welded onto the first face's corner either way round, and the other face's
edge so moved lay at the zone of a third point to rounding one way round only, a union made
A ∪ B and refused B ∪ A (find fq, 2026-11-29). Every decision about a circle is exact too (D26, 2026-11-11): whether a
line meets, touches or misses a circle and where each crossing lies along the segment
(`lineCircleDiscriminant`, `lineCircleCrossing`; the crossing's point has one owner too,
`geometry/meeting.zig`, read by the overlay, by a circle's pieces on a face and by two arcs'
distance: from the centre's foot on the line, and a difference of squares as a product, so it is on
both curves to rounding: two discs of radius 1e5 a zone apart had a union 800 zones times the radius
too large, valid, find rb, 2026-12-27; two crossings within the zone of each
other, a line or a circle touching a circle to the rounding of its radius, are one touch
at their middle (`contact`), never whichever root came first, which lies `√(2·r·δ)` off it: the
crossings' set weld, find ic, 2026-12-07, a root 4.2e-8 off a touch welded first moved a
second line tangent there off its circle, and the map had two vertices more than mirrored),
whether a point lies within an arc's turn
about its centre (`orient2d` about the centre, never an angle: no seam, no slack, and the
same answer for a vertex a little off the circle whichever piece of the arc asks; an arc
piece's sweep alike, less than a half turn or more by the side of its far end from the
radius through its near one, a whole turn only for ends on one ray, never by a slack on
the angle: under 1e-9 rad was read as a whole turn, which a piece 5e-5 long of a circle of
radius 1e5 has, 2026-11-22; and in which order points lie along an arc by the same turns
(`halfTurnOf`, `beforeOnArc`), so the pieces between its cuts are read as they were ordered:
sorted by their angles, two cuts either side of the circle on one ray to rounding tied, and
the piece between them ran the whole circle, 2026-12-27), which
of two crossings the nesting ray meets first (`compareArcX`, `compareArcXWithLine`,
`compareLineX`, a point taken as a circle of no radius), but two segments sharing a
vertex are ordered by the overlay's own order of their half-edges about it, the order the
cycles were walked by, at whatever height the ray passes: they cross nowhere between that
vertex and their other ends, so that order holds all along, where the exact crossings of
an arc whose welded end is a rounding off its circle do not (2026-11-12, the overlay
target: a ray one ulp above a vertex found an arc west of the line it leaves the vertex
east of; earlier the same day re-deriving the order from tangents got a vertex a rounding
above the ray and two level opposite tangents wrong). A tie at no vertex (an arc's two pieces at its lowest point on the ray) takes the
ray a hair above: the piece leaning east going up, level and opposite the east one, then
the one bending east. Which half of its circle a piece of an arc lies on (which crossing
it is at a height, and which way it leaves a level tangency) is told by its ends, exactly:
the first of them off the centre's x, and for the half circle between the two extremes the
way its arc runs; never by its middle's angle (2026-11-19, the overlay target, bj: an
arc's piece 4.4e-16 wide, from a vertex a rounding west of the circle's lowest point down
to it, read east by the cosine of its middle and west by its twin's, tied the east piece
on an island's ray and nested the island in the circle). Whether the arc is cut at an
extreme is told by the same comparison of its ends' x with the centre's, never by
`orient2d` of the extreme's point, whose product of the radius and an end's distance from
the centre's x can round to nothing (2026-11-20, the overlay target, bk: an arc's end the
least double east of its circle's highest point read as on that point's radius, no cut
was made there, and the west half was told east by that end). An arc's two pieces at its
lowest point on the ray are one place of it, only the inside of their circle between them,
so both are ordered against a segment that shares the arc's end past that point by the
order about that end, not the one that ends there alone (2026-11-20, the overlay target,
bo: a line through a circle's lowest point, welded with the circle 1.8e-15 east of the
point and 4e-15 over the ray, crossed the ray 2e-16 west of the point; east of the arc's
east piece about the vertex and west of its west piece by the exact crossings, with the
east piece nearer than the west, the three hits had no nearest and an island east of the
line was placed west of it). The ray starts at the cycle's leftmost point, an arc's west extreme
when the arc bulges past its ends, but an extreme within the zone of its arc's end is that
end vertex (2026-11-12: from an extreme a rounding below the vertex, the edges leaving the
vertex crossed the ray a rounding to either side, and a component's outer boundary was
nested in its own face; since 2026-12-29 the ray passes every segment of the boundary's own
component by, `Component`: all of it lies east of the leftmost point, whatever a rounding
says; and since 2027-01-01 two circles about one centre to the zone, which meet nowhere by the
cuts however near their rims come, are nested by their radii, `roundOrder`: where they touched to
rounding at the west the larger's point there tied with the smaller's or lay a rounding east of it,
and four maps of ten had the smaller beside the larger), and so is a piece's end at such an extreme for the segments the
ray crosses, by its point and its place in the order about the vertex (`weldedEnd`,
2026-11-22, the overlay target's nightly, da, dc: two circles internally tangent at their
lowest points, welded 4.4e-16 off the smaller's, which was stored a rounding below the
larger's; a ray a rounding above the vertex took the smaller circle's crossing for the
nearer by the circles exactly, and one at the vertex's height crossed the smaller's top
8.9e-16 above it, and an island beside them was nested inside the larger circle). An arc's
piece crosses the ray between its ends: where its stored circle crosses past one, a welded
end off the circle where that runs nearly level, the crossing is the end (`pieceCrossing`,
find ln, 2026-12-24: a cap's end 6e-6 off its circle, sloping 1.3e-4, crossed 0.05 west of
itself, past the vertex a ray level with it to 6e-18 left from, and a union was empty at
one half turn).
The nearest is the hit no other is nearer than, read against every hit after the fold
(`nearestOf`); where none is, the two orders (about a shared vertex, by the exact
crossings) disagree around a cycle of hits, and the ray is refused `at_tolerance` (D27),
as an order about a vertex no cyclic order holds is (`sortAbout`): folded alone, the hit
kept was whichever the fold met last, the input's order (2026-12-15, the 2D chain target,
jz: grown 2e-5 round, an arc's end welded 9.3e-6 off its circle at a cluster of three
vertices 1.1e-5 across; a hole's ray 5.9e-6 below that end crossed the arc 1.9e-11 west
of a line two vertices along by the circle and east of the line between by the end they
share, and the hole was nested as stored and left outside every face reordered; the arc
has met the ray at its end since ln, and jz's hits have an order: made alike in every
frame since merged pieces keep one circle, where 3 of 15 were `at_tolerance`).
`orient2d`, which tells an arc's turn, is exact for every finite input: where its products
or their tails near the underflow it computes in integers (2026-11-22, db: an arc from a
circle's highest point to the least double east of its lowest point, whose turn's two
products both rounded to 5e-324, read as a half circle, and its lowest point was not cut).
The other predicates are exact for every finite input too: their static filter's bound
holds through an underflow, and where a coordinate is out of the range the expansions are
exact in (zero, or between 2^-200 and 2^200 in magnitude) the same formula runs on
integers times a power of two (`predicates.Wide`), as CGAL's filtered predicates check
their filter's range and fall back to exact numbers (the audit of 2026-11-22: a point the
least double beside a circle's top squared to nothing in the filter and in the expansions,
and read on the circle; `incircle`'s lift alike, on whose exactness the Delaunay flips
end).
A cycle that runs each of its edges both ways bounds nothing, its
area 0 whatever the sum rounds to. Each such expression has bounded depth and `f64` leaves, so squaring
removes the roots and Shewchuk expansions evaluate the polynomial
(`backups/locus-plan/research/li-chen-egc.md` §2). What exactness cannot do is put an
arc's welded ends on its circle; those reconciliations (edges between the same two
vertices within the zone of each other are one edge, every vertex within the zone of an
edge cuts it, the pieces cut again until a pass cuts nothing, each edge cut once however
many inputs or contributions give it, its copies taking its pieces) are the welding's, not
the predicates'. A piece keeps its given edge's curve, however short (D28's rule in the plane):
an arc piece within the zone of its chord is one edge with a line between its ends only
where there is such a line, and is the line's then; alone it is an arc of its circle still.
Taken for its chord, as every such piece once was, it left its circle's tangent by half
its angle, `√(2·zone/r)` at the most, and what goes by the tangent at its end, an offset's
join, moved by that times the offset (the nightly of 2026-11-20, bm: an offset's arc ending
0.0012 rad short of the point to +x of its centre, where the sweeps of the sheet's arc,
two edges there by D7, met; the piece between a line, the next offset's bevel beside it
9e-4 off at 1.5, the area 82.93347 in place and 82.93419 turned).

---

## 7. Operations

Every operation is a pipeline whose phases are separate functions with table inputs and
outputs, each testable alone, and whose intermediate bodies pass the structural checker.

### 7.1 Construction

- Primitives build faces explicitly with analytic surfaces and exact edges: box (6 planes),
  cylinder and cone (two half-faces, two planar caps, or a degenerate apex edge), sphere
  (two hemispheres, two pole edges), torus (four faces), from `sew` of a closed set of
  faces whose shared edges are matched by vertex pair and curve (`construct/sew.zig`).
- Extrude and revolve share one *generator × director* table (OCCT `BRepSweep`): a
  generator vertex swept along a director edge makes an edge, a generator edge a face, a
  generator face a solid; a generator face at a director vertex makes a cap. The surface
  of each swept edge is chosen by kind: a line along a vector gives the plane through the
  line and the vector (not the line and the sheet's normal, which holds the swept copy only
  when the sweep runs along that normal: a square swept along (0, 3, 3) had its sides 3
  off their top edges, 2026-11-22, audit), an arc a
  cylinder, one for each circle of the profile (`Sides.ofArc`; looked up by the zone, two
  outlines' circles half a zone apart swept one, find pm), any other curve a linear-extrusion surface; around an axis a line parallel to
  it gives a cylinder, oblique a cone, an arc a torus or sphere, any other curve a
  revolution surface; a generator vertex on the axis gives a degenerate edge and no face.
  An edge along the axis gives no face either: one whose ends are on the axis and whose
  farthest point from it is within the zone too, the axis between its ends (a line at every
  angle). One reading, decided once a revolve (`edgesAlongAxis`, a verdict, D27) and taken
  by the faces, the caps, the lines asked as a set and the touches of the axis. By its ends
  alone an arc from the axis to the axis was one, and a half disc whose arc was one edge
  turned into an empty solid, a block with such a bite into the block whole, with no finding
  (find mh, 2026-12-26). An outline every edge of which lies along the axis would sweep
  nothing and is refused, `below_feature_size` (`refuseSweepingNothing`): a revolve never
  returns nothing, nor drops a region or a hole, silently.
  The topology is the Euler sequence `mev; (mev, mef)*; mef` (S p.144). The copy of a
  sheet's arc keeps the sheet's edge's own range, carried over with its curve
  (`copyCurve`), never asked of a vertex (find nd): whether an edge is a full turn is the sheet's decision (its two vertices are
  one), not a small difference of its ends' angles, which read an arc piece sweeping
  under the parametric tolerance (1e-5, as radians: 2.5e-5 long on a radius of 2.5, a
  legal edge) as a turn and a bit, and its extrusion was not manifold (2026-11-22, audit).
- Revolve builds in one step from exact periodic surfaces, split at the seam per D7; a
  partial angle adds two planar end faces; a full turn is closed by exact face matching,
  never by stepping around the circle (S p.142, 758). The angle is read by what it opens,
  a length: a turn short of the full one by no more than the zone at the profile's
  largest radius is the full one, its caps parallel within the angular tolerance too, as any
  two planes that are one (a needle 2.66 zones across turned 0.3 short was closed, 5 % more
  than asked for: find qp), and a partial turn whose caps come within the
  intersection tolerance of each other at the profile's smallest radius off the axis is
  refused (`below_feature_size`), their gap the chord across the turn or its shortfall,
  whichever is less, there: one rule for a wedge near 0 and a slot near 2π (find ky's
  review); against the parametric tolerance as radians, a turn 8e-6 short at a radius of
  100, a gap 8e-4 wide, was closed, and a wedge 8e-3 thick at 1000 was no angle
  (2026-11-22, audit). A partial turn's caps are decided as one set, one item per end
  holding two points of every face at its largest radius (`capFrame`, `capHolds`), linked
  by holding each other's points within the zone and by the angle, never by a key or an
  origin alone (find ky). Each of revolve's decisions at the zone is a verdict (D27): a
  point on the axis (a pole, an apex; a circle's centre, a sphere), a run of lines level
  along the axis (planes) or in their distance from it (cylinders), a turn the full one,
  and the caps' gap at the intersection tolerance, each at its limit to rounding refused
  `at_tolerance` (`ProfileFrame.decided`, `levelProfile`, `Turn.of`).
  A level line's rims lie on its surface: lines joined end to end whose ends keep one
  coordinate within the zone are a run, and its vertices are put on one value before anything is
  swept, the place of a vertex an arc or a spline also ends at, which stays, or the middle of the
  least and the greatest. A run past the zone from end to end, or through two such fixed places
  that differ, stays as drawn, each line a cone through its own two rims. Each side takes a
  surface kept for its generator's record only where that holds its rims to rounding (`Sides`),
  and every generator off the axis passes through its own ends (`Builder.sweptLines`), not
  along another's line within the zone: one between planes too, which taken for another
  outline's beside it lay up to half a zone off its own planes (find pl, 2026-12-29).
  Taken for a cylinder through the middle of its ends, and shared by sameness within the zone,
  a side leaning part of the zone, or a second outline's half a zone farther out, had its rims
  off its face with nothing said; two cones of one apex, 1e-6 of angle apart, were one, the
  second's rims, 100 from the apex, 10 zones off it (find oz, 2026-12-28). OCCT gives every
  edge a surface of its own, a cylinder where the line is upright to its confusion
  (`GeomAdaptor_SurfaceOfRevolution::GetType`; through the edge's start, so a lean of up to
  the square root of twice that times its length is dropped).
  By the plain comparisons a rectangle's side 1e-5 from the axis swept a pole in place
  and a hole 2e-5 across moved 3e5 out whole (the audit of tolerance semantics,
  2026-12-10). The profile's reach along the radius, least (on the axis's side) and
  greatest (the largest radius), is each edge's own (`curve_surface.heights`: a line's
  ends, an arc's ends and turns; the least past the axis a line's vertices', since a line's
  record may be another's within the zone of them), never its box's corners, which turn with the frame: by
  them every profile about an axis turned off the world's axes was refused as crossing it,
  and an arc's largest radius grew 14% turned 45°, closing a turn in place that it left
  open turned (the audit of curved edges, 2026-12-11). A profile past the axis by more than
  the zone crosses it and is refused; by the zone to rounding it is refused `at_tolerance`,
  as is an axis the intersection tolerance off the profile's plane, by its greatest height over
  it beside the profile, from the profile's least place along the axis to its greatest
  (`ontoAxis`: neither the point that names the axis nor a circle's seam decides). Nearer, it is
  the profile that is moved into the axis's plane, by no more than that height, or every arc
  about it ended off its vertex by as much (find sa's class); never the axis into the profile's,
  which took a point 300 out 240 zones off its place; and every distance from the axis is read
  at one size, the sheet's and the axis's (`ProfileFrame.scale`). By a plain comparison
  first and each vertex's own size after, a disc whose nearest point was the zone past the
  axis was refused by three codes and in 5 frames of 96 made (find nr, 2026-12-27). An arc past the
  axis by part of the zone is swept as drawn, its vertices there on the axis: what of it lies past
  is on the torus's tube of the other side, and an edge's distance from a torus is that from the
  nearer of the two (`check.offFace`). About a half turn the two caps then lie in one plane, over
  each other by up to twice that, and share their corners there, so no two features are near and
  `overlap.refuseNear` asks nothing: the sweep, which knows it, asks the rules
  (`refuseCapsOver`), and what they call a fault is refused `below_feature_size` (2027-01-01).
  A generator's copy of a circle
  is a record of its own at each split angle, one for each record of the sheet's
  (`CopiedConics`), as OCCT's sweep moves the curve itself: which arcs are of one circle the
  sheet decided (`weldCircles`), and no copy is looked up among the others. An arc centred
  within the zone of the axis sweeps a sphere about it, and is drawn anew first about a point of
  the axis, through the two vertices its run lies between (`centreArcs`): as drawn, beside the
  sphere, it and its rims lay up to the zone off their faces. An arc centred on
  the axis sweeps a sphere, and every copy of it lies on one circle about its centre, turned:
  looked up by the zone, the far cap's and the near one's were one record wherever the turn was
  within a zone at the rim of a half, though their arcs are the circle's two halves and meet on
  the axis alone. The far cap's arc then ended up to a zone from its vertex and from where the
  sphere's faces end, each within what the checker allows and the shell open by that strip:
  a ball of 10 zones turned 185 degrees measured 1.027 of its volume and one turned 175
  0.972, where a cap put at the half turn itself would have changed it the other way (find og,
  2026-12-27). Two caps that are one plane (within the zone of each other over the profile and
  the angular tolerance, `decidePlanes`) still are: it stands up to half the zone off each,
  and the volume is that body's, off by at most the profile's area times the zone.
  A full turn's two copies are half a turn apart, where such a circle, its centre on the axis
  to rounding, is itself again the other way round: they are one record (`itselfAgain`), and
  the second's edges run it the other way. Its two halves are the seams of the sphere's two faces and one
  run through each pole, from rim to rim, by which a dome thinner than the intersection
  tolerance is seen to lie on the disc under it (find nc).
  Where the solid's vertex is not the profile's (put on the axis, or taken for another within
  the zone), the copy's range ends at the solid's (`cover.endsAtVertices`, which a stretch under
  a general map asks too, for it multiplies what the ends miss their vertices by), and a
  free-form curve that ends at its own end, or would end past it, has that end's control point put
  on the vertex, whichever side of it the end lies (`cover.splineEndsAtVertices`, for both). An
  ellipse's edges share their copy's record as a circle's do, so the vertex one is split at, at
  its seam, is smooth and the short piece beside it no edge too short (`topology/smooth.zig`).
  An arc about a centre off the axis is split before the sweep at the point of its circle
  farthest from the axis, its torus's seam (D7), and at the nearest where that is on the axis
  and no end of the arc on the axis is within two shortest edges of it (`splitArcs`). So a
  profile touching the axis has a vertex there wherever its own vertices lie: turned fully
  `pinched`, turned partway made (find mh: touching it inside an edge, a horn torus touching
  itself was made). A vertex near the touch is on the axis too, up to √(2·r·zone) along the
  arc, and the arc between the two is along the axis and sweeps nothing; that is no line of
  the profile along the axis for the touch (`touchesBetween`). A vertex that splits one line or
  circle decides nothing: a run of edges along the axis is asked of the two curves the outline
  comes to the axis and leaves it by, their pieces joined, and where they carry on over all of
  it (`carriedOn`) the profile touches the axis at a point. A line's pieces are told by
  their vertices, on the straight way from its far end to the rounding at the size of the
  profile's vertices, never
  by the zone nor by the sheet's curve record, which two lines share within the zone by which
  was asked first: a flank at 1 in 1000 holds the first hundredth of a line along the axis
  within the zone, and a sound cone standing on that line was refused `pinched` (find mh's third
  review). So a line along the axis is one however short and however shallow the flank beside
  it, also where the sheet holds both on one record, since a line is swept from its vertices. A
  circle's pieces are told by the circle, one within the zone all round
  (`canonical.sameCircle`), which touches the axis where the other does. A corner within the
  rounding of a flank's line cannot be told from a vertex on it, and the turn is refused (D27):
  5.2e5 from the origin, where the band is 7.4e-9, a line along the axis 1e-4 long under a flank
  at 5e-5. At a zone of 1e-5 no line whose corners are on the axis is refused so within about 59
  of the origin; one drawn within the zone but off the axis is sooner, its flank rising less to
  leave the zone (within 50, at 0.9 zones off a line up to 4e-5 long under the shallowest
  flanks, at 0.99 up to 1e-4). An arc
  about a centre on the axis runs from pole to pole and stays whole, as the sphere primitive's
  meridian. A spindle's profile (an apple, a lemon, a bite of either) is sound where it stays
  on its side of the axis; across it, refused.
- A profile's regions may touch at a vertex (an outline crossing itself): the line or
  circle swept from it bounds two solids, each with an edge of its own there, one per
  passage of the profile through the vertex (`sew.EdgeSpec.copy`), never one edge of
  four faces. A swept face takes its surface record as the interner gives it, which may
  be another face's facing the other way (a plane, `Builder.facingPlane`) or placed
  from another generator (a cone's or a cylinder's `v` read from the record's origin)
  (2026-11-12: the examples `parabolic_dish` and `planetary_gearbox`). One region through
  a vertex twice (a hole touching its side, a slit) sweeps one solid touching itself,
  along the line or the circle: refused, `pinched`, by the rule the boolean refuses by
  (`overlap.refusePinched`; Leo, 2026-11-14). A sheet keeps its features apart past the
  zone (its edges meet only at its vertices, a touch within the zone a fault,
  `sketch/overlap.zig`), a solid its faces past the intersection tolerance, twice that: a
  sound sheet's strip or gap between the two across sweeps a wall whose sides, or two
  solids whose faces, lie on each other. The sweep asks the overlap rules of its solid
  where its features come nearer than the minimum feature size and refuses what they
  find, `below_feature_size`, as the boolean does of its own result
  (`overlap.nearRules`, one rule for both: the locus session on 6f83a2ff, bv, a strip two
  zones wide left by an offset and an intersection, its end face in its side's plane by
  its corners, `faces_intersect` from a sweep that asked only for a pinch); a sheet whose
  swept features keep the minimum, or come nearer where the rules find no fault, is swept
  as it is. So there are two limits, kept on purpose (Leo, 2026-12-22): every producer's
  closing rule (`overlap.refuseMade`, `refuseNear`) refuses what the overlap rules
  find, faces meeting within about the intersection tolerance, and any two features of one
  solid nearer than it, so what a builder makes is valid; a boolean's precondition on its
  operands (`pipeline.featureSize`) refuses features within `2·xsect` and the gaps, so a
  valid body, a boolean's own result among them, may still be refused as an operand below
  the minimum feature size, naming the feature. A body is valid on its own; a boolean needs room for its reach about each
  feature. One limit, the boolean's at every producer, was measured (2026-12-22, before
  find kz's fix of `overlap.nearest`): it refused 12.2% of the STEP corpus and dropped the
  edge matrix's first-step made rate from 61% to 33%.
  Planar faces and straight edges, as the rules are until M5, with one curved
  pair: a curved edge between two corners of a planar face not in its plane, by how far
  it strays from that plane (`curve_surface.farthestHeight`, the measure `curvePlane`
  lies a curve in a plane by), is a pair of `nearest`, and lying in the plane over the
  face it is a fault of the rules (`overlap.CurvedOnFace`, `faces_intersect`, run before
  the faces' pairs; at its reach to rounding `at_tolerance`), a run of arcs across a seam
  taken whole. Lying in the plane is one verdict, `curve_surface.liesIn`, with D27's band
  at the curve's and the plane's size: `curvePlane`'s `lies_in` and the rule take it, so
  they never read one curve apart (by the plain comparison a range whose farthest point
  was the reach off to rounding lay in the plane one way and crossed it the other). The faces' pairs cannot read it: a face lying in another's plane at an
  angle has no arc in that plane for an arc of its own, and its circle flattened there as
  it stood read the two faces covering a region together, or not, by their order. A lens
  of an arc and a line 1.85e-5 across, a sound face of a sketch intersection, swept a cap
  read in its flat side's plane that way while `nearest` saw no pair, its ends the side's
  corners and its arc no straight edge, and the sweep handed the solid out (the locus
  session on 21e4f795, is); refused `below_feature_size` since. An arc whose circle the
  frame is not parallel to is an ellipse there, drawn as the arcs it is seen as, within a
  hundredth of the zone (`planar_faces.addSeen`, `Circle.seenArc`, by which a slice draws an
  edge standing on its plane too): refused as `NotImplemented` before, a rod a few zones thick
  turned near a half turn, its two caps within reach of each other's planes, was made in one
  frame and refused in the next (find ps). A circle's arc
  is an edge of `nearest`'s pairs too, a run across smooth vertices whole and a whole
  circle's pieces each their own: a vertex against it by its foot, and it against a
  segment or another arc in a parallel plane by closed forms (`distance.arcSegment`,
  `distance.arcArc`: ends, the points on the line of the centres or square to the line,
  crossings), which take a revolve's circles about one axis and an extrusion's caps', and
  askew to its plane, as a part turn's two caps' arcs are to each other, where the distance
  to the circle is stationary along the other (`distance.Stationary`, a polynomial of degree
  4 or 8, about a place near the circle: a segment's nearest its centre, never an end 10,000
  away, whose own rounding is zones; find nz). A full turn's profile has no real vertex
  off the axis and no straight edge but its seams, and `nearest` had found no pair at all:
  a strip 1.5 zones wide across the axis swept two annuli lying on each other, made, its
  check refusing it `pinched` (the audit of curved edges, 2026-12-11). Edges alone were
  not enough: a strip, a slot or a pit whose level sides end at different radii has no
  circle of one near a circle of the other, only near the other's inside, and a level face
  of a full turn has no vertex that is a feature to be asked against it, so each was made
  that every part turn refused (finds na and nc, 2026-12-27). An arc is asked against a
  planar face as a vertex is, at the places its height over the plane turns or is zero and
  at the middle of a level one (`overlap.arcPlaces`). And what a part turn's caps show of a
  revolved face, the arc it is swept from, a full turn has on no cap: its generators, the
  seams it is split at, are read for it between two circles of a planar face
  (`overlap.generators`; every generator reads alike against a plane square to the axis, and
  against no other plane are they asked, so where the seams are decides nothing). An edge
  is asked against no face it bounds, though its circle's record be one within the zone of
  the face's plane, not in it; and an edge between two corners of a face, near its plane but
  over it nowhere, is as far from the face as it passes the wall through the two corners
  the whole face lies behind (`overlap.CurvedNear`): the caps of a ball turned about a half
  turn lie either side of the axis, and it was refused `below_feature_size`, or made with a
  near pair of faces a diameter apart (find ny). One entry for
  every operation that makes a solid, `overlap.refuseMade` (the pinch test, then
  `refuseNear`: `nearest` and `nearRules`), run by `Builder.finish` on every solid an
  operation made of its input (`Builder.made`: the sweeps, the hull, polyhedron) and on the
  cylinder and the cone, whose two ends no measured edge joins (one 1.5 zones high was made
  and its check called it `pinched`; the box's upright edges, the checker refuses, and the
  sphere and the torus have nothing the rules read) and by `transform`
  under a general map (its `refuseNear` under a similarity whose gaps it grew, ia). The
  cylinder and the cone run it only where their height is within what the rules can refuse
  (`Builder.apart`, `overlap.mayRefuseMade`: the reach, the gaps and the rules' bands),
  their ends being the only features apart: past it the search would find nothing, at half
  such a solid's cost again and more. The boolean runs `refuseNear` after
  its own pinch test (audit of 2026-11-22: the hull and polyhedron made a tetrahedron
  whose sides lay in its base's plane, a transform squashed one so). `refuseNear` runs the
  rules on two signs: a pair of features nearer than the minimum (`nearest`), and a face
  folded back over one it shares corners with (`foldsBack`; finds nt and nx, 2026-12-27):
  two planar faces sharing corners off one line, whatever the angle
  between them (over a hinge a few zones wide three corners within the tolerance of both planes
  leave a wide one, find ol). Each corner is on both faces, so over the region the
  corners span the two lie within the tolerance of each other (being within it is not
  transitive, Segal and Séquin's R1), and `nearest` measures nothing there, every corner
  being both faces' own. Facing one way or opposite ways: until 2027-01-01 the opposite alone,
  as a solid has a face of the other way between two that face alike, and a union of a wedge and
  a film of a hull on its side was made whose face between shared fewer corners (find 8 of the
  conditions' audit). A plate's top and a chamfer 8e-5 wide along its end lay the
  tolerance less two bands over and under a box's bottom and both took its plane (D28); the
  plate's own bottom, 0.0085 rad off it, ran to their corner, and the union was made with
  the bottom on the one face they became over a triangle 4.7e-3 long, away from the box.
  It is asked of the finished body, since only there are the faces those the maker joined:
  a wedge whose top is two triangles on one plane record, sound as built, was joined into
  such a body by a union with a box anywhere, no face of it in a coplanar group. The hull
  gave a top and the chamfer beside it one face the same way, and so refused shallow cones and
  lenses thousands of zones thick; it keeps such faces apart now (`hull_faces.merge`, below;
  find oa, 2026-12-31), and `simplify` those of a boolean's result (`simplify.oneFaces`, §7.4;
  find vc2, 2026-12-31). A first rule in the boolean's
  provenance, asked of the coplanar groups' planes, saw neither, and refused sound bodies
  too. After the rules, the distance `nearest` measured decides by itself (`overlap.Parted`):
  two features of one solid that do not meet, `xsect` apart or nearer, are the solid touching
  itself (`pinched`; at that distance to rounding `at_tolerance`), and `overlap.check` says the
  same of any body. The faces' rule passes a touch on the boundaries of both faces, as faces
  that share an edge or a corner have it, and never asked whether these two do: two corners, a
  corner and an edge, two edges, and a round wall whose rims alone the pairs hold were made half
  a zone apart by every maker, while the boolean refused the same shapes (find nu, the audit of
  thin features, 2026-12-27). Not of two solids, which may touch at a point or along their
  edges; not of two features one edge joins that are near each other where it joins them and part
  from there, the sides of a sharp corner, nor of one across the tip the other starts
  from, a cone's rim about its axis (`Parted.isTip`). Whether they part is asked all along each
  (`Parted.parts`, by `beside.course`, in closed form): a side that leaves the other and comes back
  before its end has a neck there, and one near it again at its end is let off where an edge joins the
  two there too, a corner of its own. Read at its ends, its middle and its crest, a slit was a corner
  or a wall by the frame its caps lay in, one whose crest or end is under the limit was refused, and a
  neck between those places was made (the audit of 2027-01-01). A corner is let off only where it opens
  past that distance, however far from its tip: one that closes again at the other side's far
  end is a slit, a wall where the solid is as thin going down from there (`Parted.isStrip`,
  `isWall`), refused by every maker; a hull's narrow facet and a flat's thin triangle, beside
  which no wall lies, are none. The faces' rules read the same answer (`Parted.endsSide`): of a
  corner whose short side ends 1 to 2 zones over the long one and turns away, the short side's
  face lies in the long one's plane by distance, and the face after it touches the long one, so
  the corner extruded, or turned with its long side square to the axis, was refused at any length
  and made turned any other way (find ue). It is nowhere thinner than the plain corner of its angle,
  which is made; not so where the next side is an arc that bends back nearer to the long one, a wall
  (`bendsNearer`). The side is one face, with every other at its end leaving (`oneSide`; of an arc,
  `joinedBySide`), and its end off the long side by more than rounding: on it lies a fin of no
  thickness. An end nearer than the zone was one too, over a flat side alone, so a corner was refused
  upright and made turned with the same side round. Of two faces in each other's planes one that is such
  a side is enough: the narrower lies in the wider's plane, whichever of the two that is. Two edges with the same two ends are a lens, as wide as at their
  middles (`lensWidth`). And with no gap, which widens what is read as touching and makes no
  body thinner. Two round sides whose edges do not say how near they are have a reading of their
  own there, `nearest`'s like every other, so a boolean's operand and every maker read it alike.
  Faces turned about one axis are as far apart as their generators in one half plane of it
  (`overlap.turnedNear`), which a part turn has on its caps and a full turn nowhere: its seams
  are asked, whose place says nothing, since every half plane says the same (D7), the pieces a
  latitude splits one into as one (`uniteTurned`). The stretch of the axis between two tips is a side
  of the profile too, a part turn's edge and no edge of a full turn: the two are asked of each
  other, and a tip, where seams alone end, is of its seams' solid (`Parted.seams`). So are its flat sides, which have no seam
  (`radials`): a needle of four corners, flat below, was made turned whole and refused turned in part. Arcs swept leaning are,
  seen along the sweep, ellipses of one shape, parallel at one angle or half a turn apart, so the distance of two, or of a round bar's two
  sides, is a point's from such an ellipse (`overlap.leaningNear`). A round solid or hole is
  its diameter wide, which its whole circles (`overlap.roundWidths`) or, where none lies, its
  generators say (`overlap.generatorWidth`: a torus's tube and hole, unless the generator ends
  on the axis, a spike's tip, and a generator from the axis to the axis, a ball, a lens or an
  apple); the primitives' own rules pass one by when what
  they were given is wide enough (`Builder.across`). Turned ellipses and splines are M5's. The
  sign hands out its pairs of faces, and the faces' own rule, asked of those pairs alone
  (`refuseFolded`), decides, every pair asked and the refusals gathered, so no order does. It
  says something of its two faces and of no other: every rule run on every pair, as a
  near pair of features has it, found nothing more on any chain of the review's probes, cost a small
  sound wedge joined to a plate of 400 holes clear of it 28 s for 0.3, and passed on what the
  other rules refuse of the plate by itself (the review of nt and nx, 2026-12-27). As the
  rule decides, the sign counts all that is at a limit and a corner from half the tolerance
  off the line of the two farthest apart: with every one within that, each chord between two
  of them is within the tolerance of the chain, on the boundary by the rules (a chain within
  the tolerance of its line, but on either side of it, is not). What the rule finds is
  refused `below_feature_size`, with how far off that line the corners lie; faces at the
  angular tolerance to rounding, and a point at a face's boundary to rounding, are each read
  both ways with the other either way (`planar_faces.Band`, `pairFinding`), `at_tolerance`
  where two of the four differ or one is refused where the first is not. Read together, both
  one way and then both the other, a wedge with its angle and a chord of its hinge both at
  their limits was made where one a hair less apart was refused. OCCT leaves a folded face an
  interference of its result with itself (`BOPAlgo_AlertAcquiredSelfIntersection`,
  `BOPAlgo_CheckerSI`). Faces passing through each other away from any near feature are not
  the sign's (below: a polyhedron's triangles crossing). A source test holds
  it (source_test.zig, "Producers"): every public function that hands out a body is on a
  closed list with the closing steps its calls must reach (the checker; for a made solid
  also the made solid's rules and its gaps covered), or with the reason it needs none (a
  copy, a reader, whole solids of the input); producers_test.zig runs each under the test
  moves and grades what it makes at `.global`. The
  polyhedron makes one vertex per point record the interner keeps, so points it welds (a
  corner listed twice, as an indexed mesh with duplicated vertices has it) are one vertex,
  and a triangle two of whose corners weld collapses, `edge_too_short` (a vertex per input
  index left the copies' triangles unsewn, `NotValid`: the audit of 2026-12-06, E2). The
  hull welds nothing before it is found: it takes the points as given, an exact copy once,
  and interns its corners alone, each farther than the zone from the hull of the rest and
  so from every other; the initial tetrahedron's extreme points tied exactly go by their
  distance from the points' box's centre, then by x, y, z, never by their index. Welded one
  at a time, each to the first kept within the zone, a box's corner and two points 0.6 and
  1.2 zones beyond it had the hull's corner at whichever was listed first (the audit of
  order and direction, 2026-12-10). Triangles of a
  polyhedron crossing far from any near feature (a box whose top's fan dips through its
  bottom) are the polyhedron's alone to look for, since no other maker takes its faces from its
  caller: `overlap.refuseCrossing`, a sign by exact turns on each pair of triangles whose boxes
  meet, the faces' rule on the pairs it gives, `faces_intersect`. The boolean meets one operand
  with the other, never with itself, and takes a solid of its own tolerance as valid: with such
  an operand its union was a body every rule passed and no reading of the mesh had the volume of.
  The rules on every pair cost 18 times the build of a 2,000-triangle sphere, the sign about a
  tenth of it. OCCT's makers leave self-interference to the caller's argument check
  (`BOPAlgo_ArgumentAnalyzer`), and so does the reader of a stored body here
  (`body_json.load`), which the tests and the traces of broken bodies read. A made solid whose solids touch along a line or a curve
  warns so (`overlap.warnTouching`, two edges along one curve between one pair of
  vertices), as the boolean's result does. The checker's size findings on what a builder
  or `transform` made (two vertices within the zone, an edge no longer than twice it, a
  sliver) are the input's sizes, refused `Degenerate` (`Report.onlySizes`; the hull's
quickhull takes a point within the zone of a face for on it, the interner's own measure of a
point on a plane, in model units, a point passed by at the zone to rounding refused
`at_tolerance`: relative to the largest coordinate, its band was 1e-11 in place and 3e-7
moved 3e5 out, and a box with a point 1e-10 over its top, 2e-5 from an edge, was refused a
sliver in place and made the box moved, the audit of 2026-11-22; refused too a corner
taken, or a face replaced, by an eye the zone to rounding from the hull (by its height over
the face it lay outside of, a corner beyond an edge, clearly farther from the hull than the
zone, was refused too, 2027-01-01), and a point passed by over the hull of the moment within the zone asked again of the final
faces: a point over a box's top's middle was refused in place, passed by turned a quarter
(measured against the first tetrahedron's face along the diagonal alone) and, half a band
over, a ninth corner, the audit of 2026-12-06, batch 8a; the faces an eye replaces are
those it lies over at all (exact, `orient3d`), not by the zone, so the hull of the
corners is convex, every corner under every face's plane, and two neighbouring faces whose
corners lie within the zone of the plane of one of their triangles are merged, in that plane
(`construct/hull_faces.zig`; Qhull's merge of coplanar facets; the interner still makes the
faces, the merge chooses only the plane a triangle asks it for). Lying within the zone of one
plane is not transitive, so not every such pair can be merged, and which are must not hang on
the order the triangles were made in, which a turn or a mirror changes: the pair nearest one
plane goes first, wherever it is, a face too narrow to stand alone (the checker's sliver
measure) before any other. Two pairs stay apart though one plane holds them: faces facing
opposite ways, which merged gave a loop winding the wrong way (`loop_winding`), and faces that
as one would lie on a third folded back beneath them, the middle of two corners they share with
it inside the one past `xsect` from its boundary (not asked of the third, which may be in triangles
yet, their edges no boundary of the face they become). `planar_faces.meet` asks a made body so for
the overlap rules, at any angle (`acrossPlaces`, §9.1). A face kept
apart takes a plane record of its own
(`Builder.ownPlane`). Merged in the order they were made, two facets beside the rim of a cone of
500 sides, 0.05 high, were one face over the base: hulls of shallow cones and lenses were
refused `below_feature_size`, in some orders of their points alone (finds oa and ui,
2026-12-31). By the zone, a face an eye lay over within the zone stayed
and the triangle of the horizon's edge and the eye, a face of its own, leant up to 9° off
it, folding the hull along the edge, a corner 1.6 over its plane, in one hull in six of a
run of points a few zones out along a box's edge, 2026-12-07; and a point passed by
within the zone is kept with each face it lies over (Qhull's coplanar sets) and placed
again, as an outside point is, when one of them is replaced: passed by for good against
the faces of the moment, a point 1.5 zones out of a box's bottom by its edge was left
outside the box made, and points within the zone of two faces lay up to 1.8 zones over
faces made later, 2026-12-07; the points passed by wait by their last distance, the farthest
first, since a hull that grows comes no farther from a point, so about one is measured for
each corner taken from them, not them all; and a face is the triangles of one plane joined
side to side, so two faces may share a plane's record: as one face, two parts meeting at a
point were refused `singular_vertex`, 2026-12-27; a hull of two
  cubes 1e-5 apart along each axis, corners 1.73 zones apart past the zone it welds at,
  an edge too short: `NotValid` before), any other fault `NotValid`; an extrusion's height
  is checked against the shortest edge (`check.shortest`, twice the zone), not the zone, and
  so is its rise over the profile's plane, which a leaning direction makes less of
  (`refuseLowRise`: a rise under the zone was made, both caps on one plane and no volume
  between them). A full turn of a
  region with a hole sweeps a cavity, its shell a void (`primitives.markVoids`, the
  boolean's rule: a shell enclosing negative volume).
- Loft and sweep along a path (later): NURBS skinning (A10, §10.3) and the exact
  translational sweep (10.17); the general sweep is approximated by skinning placed
  profiles with the projection-normal frame (A10.1).

### 7.2 Intersection

`intersect.surface_surface(a, b, tol) → []IntersectionCurve` dispatches on the pair of
kinds. Exact where possible: plane∩plane (line), plane∩cylinder (two lines, a circle, an
ellipse), plane∩cone (conic), plane∩sphere (circle), sphere∩sphere (circle), coaxial
cylinders/cones/spheres (circles), equal-radius cylinders with intersecting axes (two
ellipses). Coincident and tangent pairs are detected before anything else (same surface
within `zone` → the faces are co-surface and handled by imprinting; tangent contact → the
touching point or curve is recorded as a vertex or edge). Everything else — plane∩torus,
cylinder∩cylinder in general, anything with a NURBS surface — is traced by marching with
Newton refinement onto both surfaces (H p.208–216, HB ch. 25.5: start points from the
faces' boundary curves, turning points and collinear-normal points so no closed loop is
missed) and stored as a NURBS curve fitted within `approx`, flagged `approx`. Curve∩surface
is closed form for lines against quadrics and planes, and subdivision plus Newton (Farin
§4.6, de Boor's sign-change root isolation) for the rest.

### 7.3 Face splitting: the overlay engine

`imprint(face, curves_in_uv) → new faces` computes the arrangement of the face's loops
with the given pcurves in the face's UV box by map overlay (BKOS §2.3–2.4): split at
intersections and at every vertex within the zone of an edge, then split the pieces again
until a pass splits nothing (a split at a vertex moves an edge's piece within the zone,
which near a tangency moves its crossings by up to `√(2·r·zone)`; the nightly fuzzer
2026-11-10; what makes the map planar is below), splice the half-edges into the cyclic
order around each vertex with
`orient2d`, collect cycles, classify each by its leftmost-lowest vertex, link holes to
containers, label the resulting regions. The output is new loops and faces on the same
surface sharing edges exactly where the input curves lay. It is the only place faces are
split, and it serves:

- sketch booleans and offsets (the plane is the UV box),
- 3D booleans (intersection curves imprinted on both faces),
- plane sections (the plane's trace imprinted, then the section faces built; S p.187–192),
- projection (silhouette and boundary edges imprinted on a plane; S p.192–194).

**What makes the map planar** (`cutAll`; the overlay's audit of 2026-12-25). A pass runs
in one order: the crossings of every pair, their welding, the smooth vertices beside
them giving way, and only then, no vertex moving any more, one loop that cuts each edge
at every vertex on it (`cutAt`, the one owner of cuts: an edge's end on another edge, a
crossing's vertex and a vertex another pair made are one question). The passes end once
one changes nothing: neither cuts an edge nor redraws one, as a lens of arcs merged onto
another's circle does (`mergeLenses`), whose crossings no pass had asked.

They do end: a vertex cuts a line only when it is nearer to each of its ends than they
are to each other, past the rounding (`between`), so a piece is always shorter than the
line it is of. Two vertices as far from a corner as each other, each within the zone of
the line from the corner to the other, cut the two lines into each other for ever, and
offsets by two zones about such a corner were refused `limit_exceeded` (find jj's rings,
shrunk by 2.1). A line's ends lie on it, so one left uncut there meets the other only at
the corner.

That every crossing is then at a vertex holds of lines by itself, their ends being on
them. An arc's ends' vertices lie up to the zone off its circle (D26: the circle is
stored once), and two things were owned by nobody. A crossing takes a vertex within the
zone of it whose foot on the arc lies before the arc's own start, so no foot cuts the
arc there; and the stretch from an end's vertex to the circle, its link, belonged to
neither curve, so two arcs as short as the zone or two ended either side of each other
with circles that never crossed. An even-odd fill of a disc and three outlines lost the
disc so, 0.419 for 15.682 (find lv). `settle` is the one owner of the rule, asked when a
pass has nothing to cut: every crossing the pass found, and every crossing with a link,
is at a vertex both edges end at, within the zone of it. A touch (D16: within the zone,
neither passing to the other's far side) needs no vertex. Nor has every end a link: a
smooth vertex has none, its curve going on along the circle and never to the vertex, and
an arc's link is not asked against another arc of its circle, which it ends on. Where it is not, the arc is cut
at that vertex at the crossing's own place along it (kept with the piece, `places`: such
a piece starts there and not at its vertex's foot, so no vertex behind it cuts it
again), as snap rounding routes a segment through every hot pixel it crosses, wherever
its ends lie (Hobby 1999; Guibas and Marimont 1998). A link is not
asked against an edge that ends at its own vertex, where the two meet; so where a vertex's
weld and its circle's add up to a link longer than the zone (1.24 zones, of a fuzz's map),
it may cross such an edge as far out, a loop within the reach the order about the vertex
is read past. Where no vertex can be taken by
both, the sketch is refused `below_feature_size` (`NotPlanar`): features under the
minimum size, which no map holds.

The windings are held to every edge (`consistent`): the faces are labelled across one
edge each, and every other edge must then say the same, for each input whose edges close.
It is the backstop, not a proof of the map: one that does not hold (a vertex whose edges
have no one order, or a crossing nobody saw) is refused `below_feature_size`
(`NotConsistent`; as `at_tolerance`, a map that did not hold passed for a tie), and one that
holds may still have edges that cross where the windings agree.

The rule outlives the map: a boundary's pieces merged into one line (`mergePieces`) lie
within the zone of it, so no vertex and no line comes to its other side, but an arc that
ends off its circle may cross it beside its vertex. A merge asks the same owner
(`Overlay.lineClearOf`), and the pieces stay apart where it says no (find mc). The merged
line may also come nearer the rest of the boundary than its pieces do, by up to the zone:
one that would lie within the zone of a part of it, or within the minimum feature size, where
the pieces do not, is not drawn (`Neighbours.crowds`, find ub); the sheet had a gap that its
next use took for a fault. Whatever comes near a line that holds a run is near one of the
run's pieces, so each piece asks the boundary's index once, and a run reads its pieces'
answers. The boundary asked is its sides (`Sides`), every cycle's vertices that say nothing
left out of it first: of the half-edges, a vertex along one side of a notch changed how the
other side merged.

A sheet given to a boolean has been through this already. Its corners stay where they were
decided (`Overlay.settleCorners`, `isSettled`), unless the operation's tolerance is coarser
than the sheet's past its rounding, or the corner is not between two lines of the sheet and no
other edge (where a rounding starts, where a wedge touches a side: no merge asked it there): merging takes the fewest pieces that hold every vertex, so the pieces it
leaves could merge again, and a sheet joined to one far from it lost a corner each time it
was used (find uc).

As built for plane sections (`boolean/section.zig`, KupCAD's `slice`, 2026-11-12, its outline
closed by construction since find lk, 2026-12-24). The section is the solid just above the
plane, as Manifold slices (a triangle counts when its lowest corner is at or below the height
and its highest above): a face lying in the plane gives nothing, an edge lying in it is taken
from each face that rises from it, and a face only touching the plane gives nothing. One
question has one owner and one answer, which every face reads:

```mermaid
flowchart LR
  B["body"] --> G["patches: one surface's faces joined across seams (gather)"]
  B --> S["strands: one circle's arcs joined across smooth vertices (strandOf)"]
  V["corner: below, on, over (sideOf)"] --> E["strand: its crossings, each up or down (cutOf)"]
  S --> E
  T["a curve's turns, each by its own height (turnSide)"] --> E
  E --> M["patch: a mark for each crossing, a start or an end by the coedge (loopMarks)"]
  G --> M
  C["a sphere's and a torus's own highest and lowest points (crownSides)"] --> M
  M --> P["the pieces: the chain from the starts to the ends (crossing)"]
  P --> O["overlay: the faces wound once"]
```

- **Seams are gone before anything is asked** (D7; the audit of 2026-12-25). An edge with one
  curved surface on both its sides, the same way out, bounds nothing (`smooth.seamsOf`, the
  rule the sewing flags seams by). The faces it joins are one
  *patch*, whose loops step across it (`gather`, `bindLoop`), and a vertex where only two arcs of
  one circle and such edges end (`Smooth.without`) is a point of one *strand* and no station; a
  strand that closes starts at its highest point. Read edge by edge, a seam's vertex within the
  zone of the plane was a corner on it, the crossing where the slice ended: a lying cylinder of
  radius 1 sliced 1.01 zones under its crown, a seam 0.99 zones over the plane, was 5.05e-3
  wide for 8.94e-3, and a ball lost 0.99 of its circle (find ma). Finds le, lk, lr and lm had
  each made one reading of a seam's vertex agree with the crown's beside it.
- **A corner's side** (`sideOf`) is decided once, on the plane within the zone with D27's
  band. The band's size is what the corner was computed at (`Vertex.computed_at`, §6), and no less
  than the solid's farthest point from the origin (`Section.farthest`: a
  vertex, a point of an arc, a sphere's or a torus's farthest inside its face), a length of
  the shape alone: a turn keeps it, and so do the seams' places, which a sheet's build puts at
  ±x of a circle however the sheet is turned. At the farthest vertex, a disc's extrusion was
  made in some turns and refused in others by where its seams fell; with a circle counted whole
  (`|c| + r`) where it has a seam vertex, an arc between two corners would be, having one or
  not by the turn; with every circle whole, a corner of an arc of radius 1e4 is read at 1e4
  (find le). A crown at the zone to rounding is on the side of a corner its strand ends at as
  high as it to rounding (`cornerSide`), of two such corners the one on the plane.
- **A strand's crossings** (`cutOf`) are read from its stations: its corners, by their vertices'
  sides (never the curve's own ends, which lie off them by up to the tolerance: an arc whose
  corner lay 6e-6 inside its circle crossed at the corner while the corner's other edge
  crossed 1.4e-5 from it, the one-question audit, 2026-12-11), and its curve's turns
  (`curve_surface.turns`), each by its own height. A turn at a corner is that corner's
  point; a turn on the plane is a touch and passed over. The stations left are over the plane
  or not, a corner on it not, and between two that differ the strand crosses once: at the vertex
  where it is on the plane, else at the curve's root there (`curve_surface.crossingBetween`).
  So a curve leaving a vertex on the plane at a shallow angle meets it there once, however far
  on its own root lies (find fv), until it turns past the zone; then the turn is a station and
  the far crossing a second one. A turn at the zone to rounding is refused `at_tolerance`, but
  where it decides nothing, or a vertex as high to rounding was decided (find le).
- **A patch's stations** are its strands'. A height over a plane is linear along the rulings of a
  plane, a cylinder and a cone and turns only on their boundary. A sphere and a
  torus have a highest and a lowest point of their own, stations where the patch holds them, a
  corner there being the point (`crownSides`): a torus's on the half plane of its axis it leans over
  the plane to, a level one's any point of two circles, which a part turned's end arcs have for
  turns. Beside a seam or a pole a face holds what is within the zone of it (`holding`), for
  between two faces' own ends rounding leaves a gap. Whether each of the two circles the plane cuts
  from a ring whole round its axis is in it where no strand crosses it is read from the order round
  the tube of its rims and the circles it is highest and lowest on (`tubeWhole`), a pole a rim of
  no radius; a ring with a hole in it has no such order and is refused, `not_implemented`.
  The ends of a ring part turned cross both circles, but one leaning within the zone may have its
  highest point past the zone over the plane between two ends within the zone of it: with no mark
  left to end a piece it is cut exactly (`exactly`), by the ends' own heights. So it is where the
  crown is past the zone at one end alone: an end's crown parts the two circles, and where it is on
  the plane it is asked of both (`outsideRound`), never of the one it lies on by the lean or by
  rounding.
  No station over the plane: no section. None under it: its edges in the
  plane, each run as its coedge runs, the face and so the material on its left; two faces
  rising from one edge run it opposite ways and cancel (a groove's floor). No slope is read, so
  the noise in the normal of a face parallel to the plane within the angular tolerance, or of a
  cylinder beside its lowest generator, decides nothing (finds ee, ez, it and it's open case).
- **A patch that crosses the plane** has a mark at each crossing of its boundary: a start where
  its coedge goes under the plane, an end where it comes over it, the section running along
  `n_plane × n_face`. Along a loop they alternate, so they are as many, and the face across the
  edge has the same point as the other kind. The pieces are the chain from the starts to the
  ends, so every end of every piece is met: the outline closes whatever the distances are.
  Along a straight trace (a planar face's; a lying cylinder's two, each with the marks the
  section runs its way at) the marks' order fixes the chain (`chain`). Round a circle they fix
  it but for whole turns, which each stretch being in the face or out of it settles
  (`circleChain`). A run of the face's edges in the plane that it rises from is itself its
  piece (`runs`: a plate's bottom with three edges in the plane at its low end, find hp).
  On a torus it is a piece of the circle it is on alone (`risenOn`): the other, crossed by no
  edge, is still whole or none (the review of 2026-12-26).
  Before, a mark went to the trace nearest it, a gap between two marks was kept by a point of
  it inside the face, and an edge in the plane by the face's slope: three metric tests, each
  able to contradict the crossings (finds cc, ed, ff, hm, hv, lk).
- **The trace runs through the marks**, not along the surface's exact one: a vertex on the
  plane lies off that by its height over the sine of the face's slope, and beside a crown by as
  much as `√(2·r·zone)`. A line is drawn from mark to mark, a circle at the marks' own radius
  about the axis. Where a circle's marks are not all as far from the axis (a ball's wedge with
  its pole on the plane beside the ball's highest point), and on a sphere whose highest point
  is past the zone and its edges' within it, no circle holds the outline, and the face is cut
  exactly (`exactly`): along the exact circle between its edges' exact crossings, and along
  each edge from its exact crossing to the one its faces share. Whether that stretch of the
  edge is drawn and where the crossing is are one decision, an edge's, by one measure
  (`exactCut`): a stretch longer than the minimum feature size seen from over the plane is
  drawn; at it or under it the exact crossing is moved to the stretch's other end, the shared
  crossing or a vertex, and where the stretch lies between two exact crossings both go. The
  circle's arc is then bent to the moved end by a turn and scaling of the plane (`bent`): no
  point of the outline is moved by more than √2 times the minimum feature size. Moved only
  where the vertex lay within the zone of the circle too, the rim of a capped ball sliced
  7.35e-6 under its vertex was drawn 1.6e-5 long, `edge_too_short` (find lo).
- **A trace through the marks stays in the face** (`strays`). It runs beside the plane's
  exact cut, and the face's edges may cross it where the zone's reading has no crossing: a turn
  of an edge or a corner on the plane, passed over, lies up to `√(2·r·zone)` from the trace
  beside a sphere's lowest point or a cylinder's crown, and up to 7e-4 on a plane just past the
  angular tolerance. Where one lies past the trace by more than the zone, on the side its edge's
  reading does not have it, beside a stretch that is run, the face is cut exactly instead
  (`exactly`, `straightTrace`). Drawn, the trace bounded what no solid holds: a ball's wedge of
  radius 40 sliced 1.1 zones over its lowest point, a corner on the plane, had the whole circle
  through that corner, 2e-2 past its flat side (find lr); a plate tilted 0.0145 rad, a
  notch's tip 0.9 zones over the plane, was sliced straight over the tip (find ly). So it is where
  the marks themselves are no trace (`tangled`): a stretch run twice or backwards, or a line
  through pieces that meet end to end farther than the zone from the straight one between the first's
  start and the last's end (`bends`). A corner on the plane lies
  up to the zone over the slope from the face's trace, past the other wall of a slot as
  narrow, and the slot was filled: 5e-4 wide on a plate tilted 0.0145 rad (the audit of 2026-12-25).
  An edge's stretch, seen from over the plane, is drawn straight where it bends by no more than
  the zone, and an arc of a circle leaning, an ellipse from there, as the arc through its ends
  and its middle where the ellipse stays within half a zone of that all along (`seenArc`);
  else it is refused, `not_implemented`. OCCT asks the same of a section edge's piece,
  a point of it in both faces, before it keeps it (`IntTools_Context::IsValidBlockForFaces`).
- **A surface of revolution leaning within the zone** is cut exactly in a circle that is not
  about its axis: its centre is moved the way the plane leans by the lean over the surface's
  slope there, times its radius (`surface_surface.Lean`): 4e-4 for a cone 0.01 steep, radius 2,
  tilted 2e-6 rad, which moves none of it by the zone. The centre and the radius are read from
  the exact trace towards the lean, away from it and across it, or on a part of a turn where its
  own angles are nearest those (`Region.round`): a short sector may lean by the zone over its own
  extent, many zones over the ring it is of, whose other side the plane passes over (the audit
  of 2026-12-25). An ellipse's two axes differ by
  half the square of the lean over the slope, in height over the cone less than the lean moves
  it by. An arc's end on the surface's own trace is off the circle by that much, and is bent
  to by that much more (`Trace.aside`); drawn about the axis, a part of such a cone was refused
  `vertex_off_curve` (find lo). Where its centre is the axis's within the zone, the circle about
  the axis is taken instead: the circles of faces about one axis so keep one centre, where
  their own ones, each moved by its slope, may stand in a row within the zone of each other
  that the overlay can't weld. The trace alone decides (`Lean.trace`), not where a face's
  edges cross it: by the marks, of two faces moved alike one was about the axis and one not.
  The way the section runs round such a circle, and which of a torus's two a mark is on, are asked
  of the surface's own axis (`section.Axis`), never of the circle's centre, further from it than
  a narrow hole's rim is: part of a ring with a hole 1e-4 wide had the rest of the turn for its
  section (the review of 2026-12-26).

What the section leaves out is bounded in height, not in width. A strip whose every station
is within the zone of the plane is dropped, or a gap as deep filled: it is up to `2√(2·r·zone)`
wide under a crown of radius `r` (0.9 for 1e4 at a zone of 1e-5), and every point of it is
within the zone of the solid's surface. Along a leaning crown a piece is drawn straight from a mark
at one end to a mark at the other, where the crown's own edge bends: from two marks on one side of
the crown it strays by up to 1.25 zones in height, and from a corner on the plane past the crown to
a mark before it by up to about 1.6 (1.3 to 1.4 seen, the review of the conditions' audit). A crown
past the zone is kept, at its whole width. A corner off its arc's circle adds its distance from it
to the bound. OCCT's pave filler
settles the same questions in the same order (vertices on the face first, then each edge with
the face once, `BOPAlgo_PaveFiller::PerformEF`; read in its source, 2026-12-24), and a crossing
beside a vertex already on the face makes no new vertex there either. It grows that vertex's
tolerance to cover the crossing instead, by up to 1e4 times or to 0.1 (`UpdateVertex`), where
Locus's tolerance is the body's and the strip is the zone's.

Refused: a vertex, a turn or a sphere's highest point at the zone to rounding, or a round
face's axis tilted from the plane or its normal by the zone over the face to rounding
(`at_tolerance`, D27); a planar face crossing the plane parallel to it within the angular tolerance, by its
vertices and its arcs' turns (`steepEnough`, find ea and the audit of curved edges), and a
cylinder lying in the plane within the zone over its length and crossing it past its crown at
one end only, its two lines with a start and no end each (`unbalanced`; the audit of 2026-12-06,
C2), both `below_feature_size`; so is a strip of the section no wider than two zones where the
sheet cannot hold it, an edge across it too short or itself a sliver (`tooNarrow`): the sheet's
own rules name edges and faces the caller has not; a trace that is an ellipse, which has no sketch edge, naming
the face. A trace is asked for only of a patch that crosses the plane, so a cone touching it
across its axis is none to refuse. The traces come in closed form from
`surface_surface.planeSurface` (a cylinder in a
circle, two lines or an ellipse, a cone along its axis, a sphere and a torus along its axis in
circles, a torus's inner one however small, C10), which says what is parallel at the size
of the patch, its faces joined across their seams: how far apart two of its points can be
(`ownExtent`, the same however the body is turned and wherever its seams are, find ms), and of a
cylinder lying in the plane its length alone (`ownLength`): moved along its axis it is itself. It leaves
crossing or touching to the section. The face itself is not split, since a section needs only
the pieces (M4's `trim_by_plane` splits it with the same pieces). The pieces are one input of
the overlay, whose faces wound once are the section, a sheet on `z = 0`; `closedOutline`
checks what the chains promise.

Three of the overlay's decisions are made once, by geometry, not by the order its inputs
came in (audit 2026-12-04). Two circles are the same when their rims lie within the zone of
each other all round, the centres' distance plus the radii's difference (`canonical.sameCircle`,
which the body's interner reads too). The circles are welded as a set, centre and radius
together (`sketch/weld_circles.zig`): those the same as each other, through any two, are one
circle, at the centre of the smallest circle holding their centres (`weld_set.middleOf`) and of
the middle of their radii, the least and the greatest (a radius reached twice to rounding counts
once: find ij); a member not the same as it is refused `below_feature_size`, and sets standing
the same as each other are joined in turn, so no two circles of the outcome lie within the zone
of each other. A circle alike to none keeps its bits. With the centres welded first and the
radii about each after, a circle took a centre a zone from its own for another's sake, and two
within the zone of each other stayed two (find 748 and its kin, 2026-12-31). The first
circle seen kept, two discs' rims 0.5 zones apart took whichever came first, and a box's
top between them touched the one and crossed the other, two faces against one by the
operands' order. An arc's box, which finds the pairs to cut, is grown by how far its ends
lie off its circle, so it holds every point the arc is read at. Edges between the same two
vertices within the zone of each other become one: the line where it is within the zone of
all the others, else on one of their own circles, never the first arc's as such (W3); where they are
not all within the zone of it, within the zone not being transitive, the merge is refused
`below_feature_size`. Two vertices
cut onto one line at one foot to rounding have no order along it and are refused
`at_tolerance` (D27); on an arc they are the chord between them (find dz). The sheet the
boolean builds carries the overlay's circles (D28): consecutive arcs merge into one edge
only on one welded circle (the same centre and radius), and each welded circle is one
record of the sheet, not interned again; centres and radii each within the zone merged, and
the interner joined, circles the overlay kept apart, a vertex left 1.4 zones off its edge's
circle (`boolean.continues`, `edgeSpecs`; the audit of 2026-12-06, D4).
A whole circle the boundary passes no vertex of again is its two halves from its seam (the
point to +x of its centre) to the point opposite and back (`boolean.wholeCircle`), whatever
vertices the overlay cut it at: kept at the two its merge walk ended at, a section's circle
from a cone's seams' crossings and the overlay's cuts had them a quarter turn apart or one a
hair from the seam, its short arc refused `edge_too_short` at one turn about z and made at
another (a 45° cone sliced 1.1e-5 under its apex; one of radius 1 turned 3e-5 rad and
sliced through its middle; the audit of 2026-12-06, batch 4's open item).

So the seam is the parameterization's point, not the shape's: it lies to +x of the centre
in every frame, and a turn moves the shape past it. Read back by the overlay (a sheet an
operand of a boolean or an offset), a vertex where arcs of one welded circle meet and
nothing else (`Overlay.Joint`, smooth: a whole circle's halves' ends, an arc split at the
seam, an outline's arc given in two), decides nothing: the overlay joins the arcs there, and
makes none (`joinArcs`, below). One it cuts a whole circle at gives way to another input's end
within the zone of it, after those are welded, never welded with them at their middle; it cuts no edge of another curve it lies near and is no contact of two
curves (`cutAt`, `sameMeeting`); a crossing or a touch on the radius through it is on its arcs
(`onGivenArc`) and it gives way to the crossing's vertex within the zone of it, moved
there (`yieldSmooth`, nothing refused at the zone to rounding: left in place it is merged
away once the cuts have settled, the map the same); its edges are one again once the cuts
have settled (`mergeSmooth`, below), and a smooth vertex no operand's feature comes near
is the build's to merge, as before. It is no
vertex of the near-feature rule. A smooth vertex decided as a vertex was where a box's top
touched W3's two welded discs in the frame that put the seam there: cut onto the box's top
on the circle, where the touch elsewhere is the overlay's own, midway between the line and
the circle (`lineArc`, D16), 0.275 zones apart, and the union's area 2.75e-6 different by
the frame; a corner 0.3 zones outside the circle by the seam welded with the seams at
their middle in place and stayed turned; and a round join's arc crossing a line by its
seam, the zone from it to rounding in one frame, was refused there alone (find ig,
2026-12-09; OCCT keeps a closed edge's vertex as a vertex, its tolerance the bound, and
tells nothing by frame). The smooth vertices are kept in a list as their joints change,
with a count of the gone: an overlay with no arc pays nothing for them, its ends welded
and its crossings placed as before, and a pass with some visits them alone (written first
as a table of every end, a sort of every vertex and a copy of them at each pass, made with
none smooth, it made the bench's prisms 10% and its pegs 13% slower; `overlay_smooth`
counts the work, none for lines alone). The sheet the build makes is read by the same
rule (Leo, 2026-12-10: seams decide nothing): a vertex of a sheet joining two edges of
one circle record and nothing else, one ending where the other starts on the circle (the
seam `arcSpecs` splits an arc at, D7, the point a whole circle's halves meet at, a vertex
the overlay kept on a run back where it started) is no feature: the length rule measures
an arc as the run of edges across such vertices between two real ones, over the sweep
between those vertices' own places on the circle; a run that closes on itself, a whole circle no
real vertex lies on, is an answer of its own (`Smooth.Run`), measured by half its turn, what
each of its halves is long, whatever pieces it is in (each measured alone, a disc turned
1.1e-5 rad in its plane, its seam that far from its torus's, was refused `edge_too_short`
at every part turn); the vertices kept apart ask none
(`topology/smooth.zig`); and the seam's point is no point another is welded onto or refused
against (`Interner.seam`, `Builder.seamVertex`), nor is the point a whole circle's halves meet at opposite
it, in the sheet and in the solid swept from it
alike, nor the line it is extruded along or the circle it is turned along (`sweptVertex`,
`Builder.seamLines`, `Place.latitude`). The seam stays where D7 puts it. By each
edge's own length, a disc united with a triangle whose tip lay 1.01e-5 above the seam, the
build's edge from the tip to the seam was refused `edge_too_short` in place, mirrored in y
and far out, and made mirrored in x and turned, where the seam lay by the circle's other
side; an arc 2.05e-5 long with its ends 0.9 zones before the seam and 1.15 after measured
1.15e-5 from the seam and was refused there, made turned 0.5; and the seam vertex the
zone to rounding from an end was refused `at_tolerance` by the interner there alone.
The solids swept from such a sheet read the same rule, one definition for every body
(Leo, 2026-12-10): an extrusion's upright from a smooth vertex of the profile is a seam
of its side faces (`flags.seam`, G1), as a revolution's generators at its split angles are
(a full turn's both, a partial turn's middle one, never those at its ends, the caps' own
edges: find mz, every edge of both caps flagged past a half turn, so a lens 1.9e-5 across
was made turned by 3.2 and refused by 3.1), the
latitude it sweeps from such a vertex (between two faces of one torus or sphere, find mg:
no seam, it made the vertex a corner of a part turn's cap, and an arc's corner 1.05e-5 to 2e-5
from it was refused `edge_too_short` where the extrusion and the full turn were made) and
a primitive's seams are; a vertex joining two edges of one circle record and nothing else
but seams is smooth, and one where seams alone meet, inside a torus split both ways, is on
no run and no feature either (`Smooth.decidesNothing`);
which edges are seams is one rule, by geometry (`smooth.isSeam`: two faces of one curved
surface record, one way out), and no builder's claim: the sewing sets the flag by it, the
checker holds the flag to it (`seam_flag`), and the slice asks it (above), so finds mz and mg
and the torus primitive, which flagged none of its eight edges, are one fault that cannot
come back in a new builder. For it a swept surface is one record for one generator record
and one direction or axis (`Interner.extrusion`, `revolution`: a circle's two arcs swept
askew had a surface each); a seam edge takes no part in the length rule (it copies a profile's
run, which the sheet's rule measured) and none in the nearest features
(`overlap.nearest`, which the made solid's rules and the boolean's operands' feature size
read; a curved operand the boolean refuses before, M5), and a smooth vertex none in the
nearest or the vertices kept apart. The seam stays where D7 puts it. Taken for features,
the extrusion and the revolution of that disc and triangle kept a short arc between the
tip's upright or circle and the seam's, refused `edge_too_short` in place, mirrored in y
and far out, and made mirrored in x and turned. The overlap rules' face pairs read the
same run: where a face's boundary meets another face's plane (`planar_faces.crossings`,
the owner) a run of arcs across smooth vertices bounding the face is one edge between
its real vertices, asked once from its first edge (`Smooth.run`, as `overlap.nearest`
takes it; a face split at a smooth vertex has a corner there, `runOn`, though no
producer makes such a face since a revolution's planes are whole, kk and kx), its real ends on the plane by `onPlaneOf` and the run's range
lying in it or crossing it by `curvePlane`, a curve with an end on the plane asked for
its other crossings too (a circle meets a plane twice; a root within the reach's step of
that end is the end's, and so is one the curve comes to from that end without leaving the plane
by more than its heights' rounding: at 2e-7 rad the rounding far out moved it 5e-5 along the arc,
`conicPlane`, find qc's wedges); a whole circle, which has no real vertex, is one closed curve,
lying in the plane by its reach (`liesIn`) or crossing it at its exact roots
(`closedCrossings`); a smooth vertex is never asked onto a plane. Asked, a shrunk sheet's arc running up through its seam to its end on a line 2e-5
above the seam, leaving the line square, extruded, put the seam the intersection
tolerance under the side's plane to rounding and at the side's corner: the plain rules
refused the extrusion `at_tolerance` where the sweep's own, which read the run whole,
had made it, in place, mirrored in y and far out alone (find kk, the locus session on
d31792c1; older, 91bd58a0 too). A full revolution's plane (a level line of the profile
swept, an annulus or a disc) is one face bounded by whole circles, each its two arcs
joined at the split angles' smooth vertices, with no line between halves
(`sweep.planeWhole`, the owner; a centre on the axis no edge reaches then is no vertex):
a plane has no period to split, as OCCT bounds a planar face by circles alone, and its
curved faces keep their seams. Split into two halves at the split angles, the line between
them was the halves' boundary and the rim vertex at a split their corner: the overlap
rules asked that vertex onto a box's face across the rim and refused it `at_tolerance`,
and claimed a chord along the line for both halves, where the profile turned 0.3 met the
face alike everywhere (the revolve review of find kk; Leo 2026-12-16, A2, a freeze
exception of kk's class). A partial turn past a half turn is split at its middle for its
curved faces alone (each within a full turn's halves, D7), a quarter turn or more from
either cap: split a half turn from its start, a turn a little past the half had the split
within the zone of its far cap at the corners near the axis, their copies one vertex, and
was refused `edge_coedge_count` or made with a hole's wall between them left out (find oe,
2026-12-27). Its planes are one face across
the split by the same owner, a loop of the two lines at the turn's ends and each circle's
two arcs joined at the middle's smooth vertices (as OCCT's revolution makes one face per
swept edge whatever the angle). Split there, the rim vertex at the middle was a corner of
either sector (`planar_faces.runOn` reads a run of arcs only where one face holds it all):
across a box's face it took the crossings beside it into its reach (met nothing where the
full turn met a chord each cap), and at the intersection tolerance it was refused
`at_tolerance` where the turn put aside was not (find kx, the M5 entry gate's middle split
probe; Leo's A2 rule).
A face of the profile touching the axis at a point (a vertex on it, as `ProfileFrame.decided`
reads one, neither of the face's edges there lying along it) turned fully touches itself
there, a cone's apex or a sphere's pole in the whole disc's centre, which records no vertex
there: refused `pinched` from the profile, before the body is built
(`sweep.refuseTouchingAxis`), as `overlap.pinchOf` refuses a made body whose faces about a
vertex are two fans; a partial turn's faces about the point are one fan, made. Each face is
a solid of its own and asked by itself: solids may touch at a point, and another face's line
along the axis there closes nothing of this one's (asked of the sheet's faces together, a pit
whose apex is in the disc under it was made beside a face whose line along the axis ended
there; find my, 2026-12-26). A face through the point twice, its outer loop or a hole, is two
fans either way it is turned. The overlap rules did not see such a body: they meet planar
faces alone until M5, and no vertex or edge the faces share is at the touch. They now ask each
corner and each arc of a curved face against the planar faces of its solid too
(`overlap.CornersOnFaces`, `pinched`, within the intersection tolerance and the corner's gap;
an arc level with the face cut where it crosses the face's boundary, `pieceMiddles`, so that
where its seam lies says nothing); a curved face touching another away from any corner and
edge is M5's still.

A run of arcs of one circle may lap itself: an arc given in two pieces, 270° and 127°
about one centre, was joined at the smooth vertex between them into the arc from the
first's start to the second's end, which is the 37° of the lap, the input's area 3.65
weighed −0.77, a full circle short (find il, the nightly of 2026-12-10; told then by
walking each run at the ends' bits, `plainAlongLaps`). Joined now with its turn carried
(`joinArcs`, below), it is the whole circle and the arc of the lap (`addRun`), which lie
twice there with their contributions summed.

A crossing or a touch on the radius through a smooth vertex is found by whichever of the
vertex's two arcs holds it (`onGivenArc`, exact): the radii through the arcs' ends part
the turn between them, so one point is held by one arc, or by both on the radius itself.
That holds only where both arcs are asked of one point. Two circles' meeting is a
construction, and it is built from the two circles alike whichever comes first
(`overlay.CircleMeeting`: from the middle of the centres, by terms a swap negates exactly),
so that every pair of arcs of the same two circles builds the same bits. Built from the
first circle's centre, in the order the broad phase met each pair (the boxes' least x,
which a turn changes), a circle's halves met a third circle exactly at their smooth vertex,
one half met as the first of its pair and the other as the second; the two builds, 9e-16
apart, fell 3e-16 and 5e-16 either side of the vertex's radius, each outside the half it
was built with, both by orders of magnitude inside D27's band and the zone, and the
crossing was lost: the vertex stayed smooth on the third circle, the map lost two faces
(Euler's count 0 for two components) and a face's winding read −1 for 1 (the overlay
fuzzer's finds iu and iv on f546061a, turned π/4 and π/2; since fce66667, where the seam
was a plain vertex that cut the third circle itself). A line meets a circle one way only
(`lineArc`, line first), built from the line's lesser end by x then y whichever way it
runs; two lines' crossing from the segments in one order, each from its lesser end and
the segment of the lesser ends first (`canonicalPair`): built from the first edge's ends
as given, a crossing's bits were the input order's, the line given the other way round or
second (the audit of 2026-12-14, K4; a crossing of two lines, or of a line and a circle,
is now the same point to the bit whichever is given first and whichever way each runs).
OCCT's analytic intersector likewise fixes one order for a pair of curve kinds and swaps
its result (research/occt.md); two circles need no order.

#### Smooth vertices: one reading, cut on their circle, merged once (the seam review of 2026-12-15)

Where an input's arc is split is no vertex (`Overlay.joinArcs`, since the study of
2026-12-26). Before anything is welded, each input's arcs of one welded circle (`weldCircles`,
`canonical.sameCircle`) running the same way round are joined into runs, and a run is given
to the map as one arc from its first end to its last (`Overlay.strokes`), or as so many whole
circles where it has no corner. How far it goes round is added up once, from its arcs' own
turns as given and the gaps between them (`turnOn`), and is never read back from the vertices
its ends are welded into. A smooth
vertex is then only what a whole circle is cut at, two for a circle and every input's
(`Overlay.Anchors`). Seams decide nothing by that, and each question has one owner:

- Joined or a corner: by place first (`placesOf`: ends a rounding apart, one point computed
  two ways, are at one). Where as many of the input's ends arrive at a place as leave, all of
  one circle, its arcs go on as each other; of two curves, the place is the input's own vertex:
  its corner, or where it touches itself (jw). An input given closed to rounding is decided by
  that alone, no nearness asked. One input's corner is no reason another input's seam there is
  one (case A).
  An arc no longer than the rounding covers nothing and is left out before (`isPoint`): it is
  no curve of its input's at a circle's seam.
- Seams given apart: the ends of the places left over, grouped through any two within the zone
  (`joinNear`, `weld_set.groupWithin`), are joined where as many of a circle's ends arrive in
  the group as leave, in their order round the circle (`joinInOrder`), and are corners where
  not. Joined nearest pair first, a piece shorter than its seams are apart had its own two ends
  joined and its neighbours left open. A corner whose own ends are more than a rounding
  apart, beside seams each within the zone of the next, is one group with them and refused
  where no one point holds them all.
- A run whose ends are within the zone of each other is a point, with no corner of its own, or
  whole circles, by its turn (find jq; an arc of 359.9999° closed by one of 2e-6 rad was
  nothing, the circle gone). A circle whose diameter is within the zone is a point (at it to
  rounding refused, D27).
- After the corners are welded a run is held to its turn once (`addRun`): the arc from the one
  vertex to the other, and as many whole circles as it was given past that. Corners welded past
  each other, a run between them, are refused `below_feature_size`; corners welded into one
  leave a point or whole circles.
- Which of two runs of one circle over each other ends at a corner, and which goes on past it,
  the joining doesn't tell, as both ways cover the circle alike. A sheet that is another map with
  their ends exchanged is refused `below_feature_size` (`refuseUntold`), which takes two things.
  One is how often the circle is covered: a run whose two corners are one vertex is as many
  whole circles as are nearest its turn, so on a circle about the zone in radius the count may
  hang on the pairing. The other is what the runs are read as, where the corner's vertex is
  farther than the zone from the circle (on it, the run that goes on is cut there, and the map
  is the same): one way may have an arc within the zone of its chord and the other a long arc
  round. The runs over an end are looked up by circle and place, so a sheet of many arcs asks
  few, and all the refusals are gathered before one is reported, so the order of the rings
  chooses none.

An input whose ends at a place are a rounding apart is left closed by these. One given closed
that they leave open is refused (`refuseOpened`), as the windings of an open input say
nothing: a corner whose two ends are farther apart than a rounding, beside seams in a chain
each within the zone of the next, where which ends are the corner's can't be told.

Until then every arc's end was a vertex, and the smooth ones were welded apart, circle by
circle, first through any two within the zone, then in their order round the circle, parted
where a set was wider than the zone. The weld moved them, and how far an arc turns was read
back from where they came to stand: a short arc whose two ends stood in the other order ran the
whole circle, a disc of ten zones in six arcs wound twice, one of two zones split every 1.6
was nothing (find mk), and each rule for which seam is which vertex's, and which gives way to
which corner or crossing, left another such case. cadrs' `ArcRun` adds up its arcs' sweeps
so, and CavalierContours merges arcs of one circle before its overlay
(research/audit-2026-12-26-arcs-of-one-circle.md).

What the reviews before it settled for the whole circles' two vertices, and the meetings:

- On this circle: a seam gives way to a plain vertex (`Anchors.at`) or a meeting's place
  (`yieldSmooth`) only where that point lies on the seam's circle (`nearestOnCircle`, the
  cut's `onCircle`, at it to rounding refused as the cut there would be), within the zone
  of the seam. Within the zone of the seam point alone, which lies off its circle by up to
  half the zone (a copy's radius welded, an end given off it), a triangle's corner 1.3
  zones inside the circle took the seam, and the map changed with where the seam was
  (case B). The nearest to its place gives way first, and one stays where giving way
  would leave its circle one vertex: a disc a zone across, both its vertices within the zone
  of a touch, was two arcs from the touch to itself, and nothing.
- Touch or crossing: `contact`'s, one decision for a circle met by a circle (`arcArc`) or
  by a line (`lineArc`), each giving it the exact sign of crossing and the gap or the
  nearer crossing's depth, and building the touch point its own canonical way (midway
  between the nearest points: on the line of the centres, from both circles alike; from
  the perpendicular's foot, the line from its lesser end). Crossing by a rounding (D27's
  band, never the zone) is a touch, as missing by the zone is: turned 3.665 rad, mirrored
  and 3e5 out, a unit circle and one of radius 0.4 touching it inside crossed by a
  rounding at two points 1.24e-5 apart where every other frame gave one touch (case E),
  which is find jw's mechanism: a sheet's two circles touching at its vertex, far out two
  crossings 1.4e-5 apart, the sheet not simple. The line kept its own rule after that, and
  a triangle's side tangent to the unit circle, turned π/6, mirrored and 3e5 out, crossed
  it at two points 1.08e-5 apart where every other frame gave one touch (928 of 8000 of the
  line-tangent family 3e5 out, Leo 2026-12-15). Crossing by more, however little, is two
  crossings, the lens between them merged where it is thinner than the zone
  (`mergeLenses`), as before.
- Where a kept vertex goes: a run back to one vertex keeps one opposite it, a closed run
  (a circle nothing meets) its least and its greatest (`mergeSmooth`): a mirror or a turn
  takes the pair to the pair, where its least and the point opposite it was another pair
  mirrored (336 of 9000 of the symmetry test's overlays differed). A lens's keeper on one
  welded circle keeps its bits (`lensKeeper`), so its smooth vertices still read it as
  theirs.
- Two of them, always: a smooth vertex stays where giving way to a meeting's place would
  close an arc of a half turn or more on one vertex (`yieldSmooth`, `closesRound`). On a
  circle two zones across both were within the zone of one crossing, and the circle, its
  halves each from that place to itself, was gone.

An input's own corner given twice, its arc split 0.3 zones from it and the short piece
nothing, is welded at the middle of its two given points, as any corner given twice is (W2).
A smooth vertex never moves a plain one (W3).

A smooth vertex cuts every arc of its own circle through it (`cutAt`, `smooth_circles`),
and nothing else (a pass cuts only once every smooth vertex beside its crossings has given
way, `yieldSmooth`, each cut where its vertex then stands. Cut before, a copy of a circle
touched at a seam of both circles ended at the gone vertex, 2.2e-16 off the touch, a face
labelled 0 for 2, find jv; and two cuts of one arc kept the order they had before one
moved past the other, its pieces run back over each other, find lt, 2026-12-25): there it is a vertex of that circle,
which all of the circle's arcs end
at, as two overlapping curves are split at each other's ends (CGAL's overlap, OCCT's
common block). So every input's and every copy's arcs of one circle share its vertices,
and no arc is joined while the passes cut. Once the cuts have settled, the map's smooth
vertices of degree two are merged away (`mergeSmooth`, CGAL's `remove_redundant_edges`
and its `Are_mergeable_2`): both edges arcs of one welded circle, running on the same way
round, each input's contribution to one the same as to the other. An arc does not end
where it starts, so a run of such edges back to the one vertex it leaves, or to one on the
same ray from the centre (`runGoesRound`), keeps one smooth vertex, placed opposite that vertex through the circle's centre, and a closed run keeps
two, its least and its greatest by x, then y. The choice is the circle's, made once, of
the vertices every input's arcs end at, and a kept vertex lies on the circle alone: a
closed run meets nothing, and opposite a run's one vertex nothing meets the circle (a
curve within the zone of it there would cut it, a second vertex of the run). So the
choice changes neither the faces nor their labels. Kept where an input put it, the seam
farthest from the run's vertex was still within the zone of the curve touching the
circle there where every seam lay near the touch, and the pieces' order about the touch
misread: a circle touched inside, its seams 1.5 to 10 zones either side of the touch, 4
edges and no face (the review of 2026-12-15; iw's mechanism, why the vertex was placed
opposite before). Where a merge went, the pieces are cut once more: two arcs merged
between the same two vertices may lie within the zone of each other, a lens, merged as
any is (`mergeLenses`); near-tangent circles' pieces through a touch that rounds to two
crossings far out were left as four edges between two vertices, the map not planar (two
discs tangent inside at radii 10 and 10.001, 1.4e6 out, and find jt, the smoke on the
redesign's first draft: a circle touched inside exactly at the other's seam, 3.6e6 out). A circle
split in halves or in quarters at its extremes keeps its east and west vertices either
way, as a sheet's disc has them (D7). The merge is made before the order about the
vertices (`order`), on the arrangement's edges, as the last of the cut passes (`cutAll`):
at a vertex that stays, the edges leaving it are the same curves either way.

What this replaces, and why. Each input's runs of a circle were joined at their smooth
vertices pass by pass (`joinAtSmooth`), a closed run kept every vertex while the passes
cut and then the least and greatest of its own (`keptOnRuns`, O1-b, 23c11ddd), a run back
to one vertex placed its smooth vertex opposite it pass by pass (`joinAtSmooth`, iw) or
onto the plain vertex there (`giveWayOpposite`, jc), and several inputs' runs at one vertex were joined
class by class (`joinAcrossInputs`, `pairedAt`). The vertices kept were each run's, and a
smooth vertex cut no arc: a circle given twice, by two inputs or by one, in halves and in
quarters, turned a quarter, kept the halves' ends for the halves and the other two quarter
points for the quarters, and the halves passed the quarters' vertices uncut, the map not
planar (Euler's count −1 for 2, a face's label −1, 0 for 1 or 2: finds jn, jo, jp, jr and
js, the overlay sessions on aef0aa4f, 2026-12-15; jp's centres 1e-15 apart, jr's copies
the opposite ways at 45°, js at the same bits). Halves at east and west against halves at
north and south were two discs over each other, each input labelling half the disc,
before O1-b too, and a circle with one plain vertex kept a seam its inputs' order chose
(the reordered-inputs oracle, the K6 case). The review's family, one circle given twice
split in 2, 3 or 4 at other points, by one input or two, with a triangle touching it or
none, turned by twelfths of a half turn, mirrored and far out: 11530 of 20736 failed on
aef0aa4f. Before O1-b, the joins kept by luck the vertices the copies shared. The earlier
history: a smooth vertex left beside a plain one stood as its arcs' end, the plain vertex
cutting neither (jc); a whole circle's seam 1.5 zones from a touch left a piece 1.5e-5
long whose chord misread its order (iw); one input's circle given twice, a smooth vertex
never joined, another input's arc along it passing uncut (jm). Each is now the cut on the
circle and the one merge.

A sketch boolean refuses, as the 3D booleans do, features of two of its sheets nearer than
the minimum feature size, twice the zone, that do not meet: a vertex of one sheet and an
edge of another it was not cut onto (`Overlay.nearAcrossInputs`), or an arc of one where it
turns toward an edge of another (its point whose radius is square to a line, or on the line
of two centres), on the arc (strictly, or on a smooth end's radius: a seam decides nothing)
and clear of its plain ends, past the zone of the edge (within it the two meet) and within
twice it: nearest there, or farthest between two crossings, a lens (`NearTurns`; find is,
a sketch intersection's lens of an arc and a grown side 1.85e-5 across, extruded with its
cap in its side's plane; Leo, 2026-12-10). Refused `below_feature_size`, or `at_tolerance`
where no pair is clearly near and one is at a limit to rounding; against twice the zone
every pair is read with D27's band at one size for the whole overlay: the largest of its
points' lengths from the origin and its circles' reaches (`|c| + r`, which points on an
arc are computed from), a length, which a turn about the origin keeps. Like the 3D
booleans it reads the whole model's size, not the pair's (`overlap.refuseNear` takes
`check.extentOf`, the same lengths, the paves and the operands' feature size that and where
the operands' lines and planes are computed, `check.computedAt`; a slice its
solid's farthest point and where its lines and planes are computed, `Section.farthest`, each arc it cuts read at its own size). The
overlay's other bands (an end on a line or a circle, two curves touching, a lens's
thickness, an arc's turn at its end) and the offset's corners stay at the size of what each
measures, its points' lengths and its circles' reaches (`overlay.magnitude2`,
`circleReach`; the offset's grown by the offset, `Band.cornerSize`), as large as what they
are computed from and kept by a turn alike (§9.2; find lj). Read at the vertex's
size, a strip's corner at the origin the minimum feature size from a side cut at 1.5 was
refused `below_feature_size` or `at_tolerance` by how a turn rounded the cut; read at the
points alone, a shallow arc's turn under a box, and a vertex cut from an arc read against
a third sheet's line, the same (find lb and its reviews). The checker's edge-length rule
reads a body's one size the same way, its largest vertex's length and its circles' and
ellipses' reach; an extrusion reads its height at its vertices' lengths. It is asked once the result
is otherwise made, so a refusal of the build stands (Leo, 2026-12-04). A disc dipping 1.01
zones under a square's top, its lens of the two taken away by a difference, is refused
since (Leo approved, 2026-12-10).

### 7.4 Booleans

Inputs `a`, `b`, op ∈ {union, difference, intersection}. Stroud's stepwise algorithm with
Hoffmann's once-only incidence rule and OCCT's "paves" vocabulary:

0. **Reject**: AABB of bodies, then face pairs through the BVH (leaf boxes inflated by
   `zone`). No overlap → the containment table (A in B, B in A, disjoint) answers without
   geometry (S p.137–139).
1. **Interfere in dimension order** (OCCT `BOPAlgo_PaveFiller`): vertex–vertex, then
   vertex–edge, edge–edge, vertex–face, edge–face, each within the candidate pairs. Two
   things interfere when their distance is at most the sum of their gaps plus `xsect`,
   the gaps summed first, `xsect + (a + b)` (`incidence.jointReach`), so the limit is the
   same bit for bit whichever is named first (summed in the order given, two vertices
   3.500000001421086e-5 apart with gaps 9e-6 and 6e-6 were apart one way round and at the
   tolerance the other: the symmetry audit's find C, 2026-12-10).
   That "on" is written once, in `geometry/incidence.zig` (a vertex's reach, the
   tolerance and its gap; D27's band about every limit), which the paves, the
   simplification, the provenance and the overlap rules ask (OCCT's `IntTools_Context`;
   2026-11-15, the M0–M4 review: a predicate written per stage was decided with two
   measures, about 30 of 54 fuzz fixes); an edge's end is on a face for edge–face as
   vertex–face decided it, within its reach of the plane and inside the face or on its
   boundary, and only then is the edge's crossing of the face that end (OCCT's `PerformEF`:
   an intersection at an end is the end's where the end is on the face, `CheckFacePaves`,
   or can be put on it, `ForceInterfVF`; else a new vertex). An end within reach of the
   plane and outside the face is on nothing of the face, and the edge's crossing is placed
   as any other: taken for vertex–face's by the plane alone, it was nobody's (the nightly
   of 2026-11-20, bp: a hull's corner 1.5e-4 from the plane of a box's side, 2.5e-4 from
   the side's edge, which a union had left 1e-4 off that plane, D28, its foot on the edge's
   footprint; the hull's edge from the corner crossed the side 3.7e-4 on with no vertex,
   the hull's section of the side ended inside it and the side's fragment read both sides
   of the hull from the spur, `unclassified`). Find ku supersedes bp's own case, its foot on
   the edge's footprint exactly: on the face's loops to rounding, read inside and refused
   `below_feature_size` (Leo, 2026-12-19; feet clear of the footprint as before).
   Coincident vertices merge into one with the enclosing ball; a vertex on an edge or an
   edge crossing an edge splits the edge there (`mev` split form) on its shrunk range;
   collinear overlaps become *common blocks* (one edge record shared by both bodies).
   A vertex's gap is fixed by vertex–vertex and never grows after it (T5; OCCT grows
   tolerances and re-runs the lower stages for those vertices, `RepeatIntersection`: here
   a point made later that would need a larger gap is refused). This catches every
   touching and coincident configuration before any curve is computed.
2. **Face–face** (§7.2) on the remaining pairs gives intersection curves with pcurves on
   both faces. A curve's ends snap to the vertices of stage 1; a section edge is created
   only where no existing edge already covers that piece of the curve (OCCT's rule;
   SolveSpace's `EDGE_PARALLEL`). Coincident faces produce no curve: they are marked
   same-domain and handled in step 4.
3. **Imprint** the section edges on both faces (§7.3). The same edge record is used by
   both bodies' coedges, so the seam is already stitched; loops are walked by taking, at
   each vertex, the outgoing edge with the smallest clockwise angle in UV.
4. **Classify** each face fragment once as in / out / on-same / on-opposite the other body,
   by one interior sample point through the point-in-body classifier: a ray along the
   fragment's normal, the nearest hit strictly inside a face decides, a hit on an edge or
   vertex or a tangent face retries with the next direction from a fixed table (never a
   random one: determinism), a bounded number of times (H p.76–80; OCCT
   `BRepClass3d_SClassifier`; SolveSpace's six-direction table). Same-domain faces (same interned surface,
   equal edge sets after imprinting) are decided by normal agreement, never by sampling.
5. **Select** by Mäntylä's table (S p.137): union = A out ∪ B out ∪ on-same; difference =
   A out ∪ (B in, flipped) ∪ on-opposite; intersection = A in ∪ B in ∪ on-same. The
   general form, OCCT's General Fuse (compute every cell once, then any operation is set
   algebra on cells, and a fused face survives when it bounds one cell or two with the
   same orientation), is the planned route for N-ary batches once the two-body pipeline
   is solid.
6. **Assemble**: faces into shells by connectivity, choosing at a shared edge the next face
   by dihedral angle; orient consistently from the kept faces' `same_sense`; classify
   shells as outer or void by the point at infinity and nest voids into the nearest outer
   shell; a non-manifold edge (four coedges) becomes two edges in two shells (S
   p.126–127).
7. **Simplify**: merge faces on the same surface record across edges that are now interior
   (coplanar annihilation and its curved analogue), subject to D7: one record is one plane
   as the paves decided it (D28), and two faces of two records stay two, however near
   their planes (merged where their corners lay within the tolerance of each other's
   planes, two faces of a flat tetrahedron, 1.2e-4 rad apart about their edge and cut to a
   strip along it, became one face lying on a third: find br, 2026-11-20); remove vertices of
   valence two on a single curve, or on two lines the same within the tolerance (the
   later edge given the earlier's line: OCCT's `UnifySameDomain` joining edges, D28; two
   lines holding the run as near its faces to rounding, the line through the run's ends,
   an exception to D28, find gk; records of one line to rounding, the nearest of them, as
   a common block's piece keeps, never the least record: the records are numbered as the
   result's pieces are built, in the operands' storage order, and a step's edge held by
   two records 1e-12 apart took the one in the faces' planes as stored and the other with
   the operands renumbered, the area 7.5e-13 apart, the renumbered move, 2026-12-13);
   collapse edges below `δ` (and within `canonical.largestBand` past it, the margin for the
   checker's measure the same wherever the model lies: by the edge's own coordinates' band an
   edge 1e-9 past `δ` was kept in place and collapsed 3e5 out, the audit of 2026-12-06, F1;
   an edge at the margin's own limit to rounding refused `at_tolerance`, D27: by the plain
   comparison two boxes stacked that far apart sideways kept their union's slivers whole 3e5
   out, collapsed an edge of one in place and one of each turned, the audit of tolerance
   semantics, 2026-12-10;
   whether one may go decided against every short edge of the pass, a loop keeping three
   edges once all its short ones go, not against those the edges' order took first: a
   sliver face's two short edges kept one corner in place and the other mirrored; with
   every copy, one a spur in a face's loop where a solid touches the face along the edge
   leaving that loop, as OCCT's small edge removal takes the edge out of every wire that
   uses it: none that was a spur taken, a hull's corner a tolerance inside a thin plate
   left the union an edge of 1.39e-5, `NotValid`, where the difference collapsed it, find
   ib, 2026-12-07)
   with every short edge joined to it at a vertex, one cluster at once (`settle`, OCCT's
   `BOPTools_AlgoTools::MakeVertex` of a connected group of vertices: edge by edge, the
   second of two short edges from one vertex across a sliver 2e-5 across was decided after
   the first had moved that vertex to the middle of its ends, by the edges' order, which a
   mirror turns, and the union's vertex stood 1.4e-5 apart, find ii, 2026-12-09; the
   two-vertex case of the same rule, `cheaperEnd` until then; the shortest edge taken
   reported, `simplify.Collapsed`, for the overlap rules the boolean then runs, a collapse
   having laid a hull's edge in a box's side, find in, 2026-12-10)
   into the member nearer the lines that move to it (the member whose largest distance
   from the other members' edges' lines leaving the cluster is the least, each member its
   own point as the paves merged it; kept at its start, which goes by the way the
   edge runs and so by the operands' order, a corner needed a gap past the zone where the
   other end needed one within it, the audit of 2026-11-22; several as far to rounding,
   into their centroid (the middle of two; each coordinate's sum correctly rounded,
   `predicates.roundedSum`, so neither the members' order nor a mirror rounds it
   otherwise), carrying the members' gaps, a member's record kept, the first the
   merge takes (by the edge's start, a vertex where two solids touch was refused as the end
   merged away one way round and the edge went mirrored, find fm's family, 2026-12-06),
   refused `at_tolerance` where that point
   does not hold every line moved to it within the tolerance and the zone, an exception
   to D28, audit A's site 33, Leo 2026-12-02), the vertex kept given the gap
   that holds the lines moved to it
   (as the builder gives a vertex it puts on an edge; the 10K session, 2026-11-18); every
   edge it edits covered again where it now ends (`cover.coverEdge`, the one rule with
   the builder's `coverFaces` and the builders of what an operation makes of its input,
   which cover a made solid's edges before its check, a pcurve's lift on a curved face
   too, measured at the checker's own samples (`check.pcurveLift`; OCCT's
   `SameParameter`): a sheet's vertex off its arc's circle within the zone, swept, gave
   an edge through it whose pcurve lifted onto the arc's surface its offset away, and a
   valid sheet's extrusion or revolution was NotValid, batch E's probe, cr, 2026-11-22; a run joined into one edge gives the run's ends the joined
   edge's gap, and the edges moved to a kept vertex their heights at the new end and the
   vertex their gaps, as OCCT re-validates tolerances after `UnifySameDomain`; a joined
   edge took its largest piece's gap and left its other end its own, smaller, the audit
   of 2026-11-22); `compact()`.
8. **Check** (§9): the result must pass every rule or the operation fails with the finding.

The stages as `boolean/pipeline.zig` runs them, each a module with tables in and out:

```mermaid
flowchart TD
    in(["a, b, op"]) --> operands["Operands<br/>solids, valid at the merged tolerance, within the scale guard"]
    operands -- "one is empty" --> empty["the answer without geometry"]
    operands --> pave["0–2 · pave.zig<br/>boxes rejected; interferences in dimension order<br/>(VV, VE, EE, VF, EF); face–face sections"]
    pave -- "they meet" --> imprint["3 · imprint.zig<br/>each face split in the overlay into fragments"]
    pave -- "they meet nowhere" --> whole["the containment table<br/>faces whole, each shell classified once"]
    imprint --> classify["4 · classify.zig<br/>each fragment in, out, on-same or on-opposite"]
    classify --> select["5 · select.zig<br/>Mäntylä's table: the fragments kept"]
    whole --> select
    select --> assemble["6 · pipeline.zig<br/>the kept fragments sewn into shells, outer or void"]
    assemble --> simplify["7 · simplify.zig<br/>faces merged and edges joined, by Euler operators"]
    simplify --> check{"8 · the checker"}
    check -- "passes" --> body(["a valid Body and its Report"])
    check -- "a finding" --> err(["an error naming the entity"])
    empty --> body
```

Any stage may refuse with a typed finding; `Report.failed_in` names the stage. The assembly
is checked structurally before the simplification, whose Euler operators need a
structurally valid body, and the result geometrically after it.

Batch unions and differences (KupCAD's chains) run as a sequence; a disjoint union is a
multi-shell body, an empty intersection an empty body (not an error). Materials and tags
flow through step 3 (copied) and 7 (unioned).

**The general path first (D17, restated 2026-11-12 with OpenGeometry as the evidence,
`backups/locus-plan/research/opengeometry.md` §4):** OpenGeometry grew a table of handlers
by operand family before its general path, which reached 25k lines and refuses in 5–27 s.
Locus has the one general imprint–classify–assemble pipeline; a fast path (the containment
table of non-overlapping operands, a box against a box) may sit in front of it only as an
optimisation giving the same answer, and a refusal always comes from the general path's
own analysis, naming the entity, never from a missing handler.

**As built for planar solids (M4, 2026-11-12; `boolean/`, the phases in this order, each
importing only those before it, which the layering test holds):**
- `pave.zig`: `a`'s vertices each a merged vertex, `b`'s merged with the first of `a`'s
  within `xsect` (every comparison with the tolerance refusing a distance within rounding
  of it, `at_tolerance`, D27; the centroid of their points, the gap reaching the furthest, `Ball`
  (OCCT's box centre for two points; for more a box's centre moves with the axes); a ball
  past the zone, gaps a chain recorded or the centre's rounding at exactly `xsect`, refused
  there as `Degenerate`, `gap_too_large`);
  vertex–edge for every merged vertex against the edges of the operand it holds no vertex
  of (on the segment within `xsect`, its gap and the edge's, the larger of its ends'
  (`incidence.Decider.onEdge`; the segment lies within them of the edge's curve), its
  foot in the edge's shrunk range:
  beyond `xsect` and the end's gap from either end; an edge whose shrunk range is under
  `2·xsect` is not split but refused, `TooSmallEdge` naming it; both lengths decided as
  every distance is, a foot at a strip's bound to rounding refused `at_tolerance`, D27, as
  it was a pave or the strip's refusal by the rounding a placement moved, 2026-11-18);
  edge–edge by the closest points of the two segments (parallel only when their
  directions' cross product is zero to its rounding: `parallelLines`), within `xsect`
  and both edges' gaps (`edgesMeet`; by `xsect` alone a box's edge between corners with gaps of 3.5e-5, its
  face in another's plane by them, missed that face's edge crossing it, 2026-11-16; a
  crossing whose vertex would lie past the zone from both refused, `gap_too_large`, as a
  vertex–vertex ball past it is; the pairs taken nearest first, so which crossing a merged vertex stands
  for, and which others share it, is the nearest meeting's, not the numbering's: a
  tetrahedron's apex 2.5e-5 from a hull's edge, its edges crossing that edge exactly and
  6.9e-6 and 1.6e-5 off, made the union one way and refused it mirrored, cj, 2026-11-22;
  pairs as near taken the steeper first, by the sine of the angle between the lines: an
  edge parallel to a face is as near every edge of it it passes, and of two crossings of
  one edge the steeper's point is the nearer to the other's line, so its vertex stands for
  both where either can; a box's edge 1e-5 inside a solid's bottom crossed two edges at a
  corner of it 4.4e-5 apart, at 76° and 34°, the shallow crossing first in the numbering's
  order, its vertex 4.27e-5 from the steep edge within reach of both faces of it, refused
  `below_feature_size`, and made mirrored, ft, 2026-11-29; as near to the rounding at the
  largest coordinate the tolerance takes, `canonical.tieToRounding`: to the crossings' own,
  gaps 1e-12 apart were nearer first in place and steeper first 3e5 out, the audit of
  2026-12-06, A1; pairs as near and as steep to rounding a set no measure orders, decided
  as a set by the rule edge–face's crossings as steep take (`tiedBalls`, OCCT's
  `TreatNewVertices`): the crossings of the pairs that meet as the paves stand before the
  set merged into balls, each pair crossed at its ball, the set's refusals gathered and the
  first by §4.1's precedence reported, `crossTied`, `tiedCrossings`: taken in the storage
  order, a tetrahedron's corner on a chain's face off its corners' plane, its two edges
  crossing the face's edge mirror images, put the union's vertex 2.4e-5 apart across the
  tied plane as stored and renumbered, and two plates nudged 0.5 and 1.25 tolerances
  apart, a corner's upright edge crossing the other's bottom and top edges as near and as
  steep 2 apart, were refused `at_tolerance` at the bottom crossing as stored and
  `edge_too_short` at the top one renumbered, the edge matrix's renumbered-operand move,
  2026-12-13; merged at their ball the tetrahedron's crossings lie 3e-5 from an edge they
  pass within 2e-5 of, refused `below_feature_size` in every order, Leo 2026-12-14)
  (parallel lines skipped: their overlaps
  are made of vertex–edge's paves; two edges with a pave in common skipped, two straight
  edges meeting once, there, however far the computed point is: at a shallow angle they
  run within `xsect` of each other for `xsect / sin θ`; a crossing on both segments in an
  end's strip refused, `TooSmallEdge`, as vertex–edge refuses a vertex there, the end not
  being on the other edge, 2026-11-16), the point welded to a merged vertex within `xsect` or
  new, then tried against every other edge (a merged vertex already there stands for the
  point only within its reach, `xsect` and its gap, of both edges, edge–face's of the edge
  and the face, as vertex–edge and vertex–face decide "on"; beyond it the features that
  made it come within twice the tolerance of the one it misses: refused,
  `below_feature_size`, 2026-11-15: a hull's edge by both front edges of a plate 2.5e-5
  thick, whose top edge ended 2.56e-5 off its line); vertex–face; edge–face where an edge's ends lie
  on either side of a face's plane, neither on the face, and the crossing is in the face (the
  point, as edge–edge's, tried against every other edge of both operands, its own's too,
  `crossingOnEdges`: tried against the other's edges alone, and only on the face's boundary,
  a wall's bottom crossing a union's edge 2.24e-5 from its corner, beyond the corner's reach,
  lay 2.08e-5 from the corner's other edge, on it by that edge's gap of 5e-6, its foot in the
  edge's end strip, and the edge was neither split nor refused there: the paves' canary,
  finds gu and gt, 2026-12-03; refused `edge_too_short`, as vertex–edge refuses a vertex
  there), or a
  pave the edge already has on the face, an edge meeting a plane once (at a shallow angle
  the computed point can be several `xsect` from where edge–edge met the face's edge;
  the crossings of both operands taken steepest first, the sine of the angle the edge
  crosses the plane at, so which crossing a merged vertex stands for, and which others
  within `xsect` share it, is the least uncertain crossing's, as edge–edge's nearest
  meeting, not the operands' order or the numbering's: a tetrahedron's apex 3e-5 over a
  box's top, its three edges crossing the top within `xsect` of one another, put the
  intersection's apex 5.8e-6 apart as the hull, drawn turned a quarter or mirrored,
  numbered its edges, the audit of the ties, finding 6, 2026-11-25; crossings as steep to
  rounding, their sines read over the shorter edge's length (`canonical.sinesTie`, find pu),
  decided as a set, never by numbering: each one's point, those
  within `xsect` of one another (`decide.merged`) joined, and sets whose balls merge joined
  until none do, each set welded at its `Ball` as vertex–vertex places one, OCCT's
  `TreatNewVertices`, a ball past the zone, edge–edge's sets' too, refused
  `below_feature_size`, as where one of its crossings comes first and the next misses its
  vertex, no gap being at fault (`Filler.weld`, 2027-01-02): a regular
  tetrahedron's three edges crossing a box's top as steep but for rounding put the
  intersection's apex 1.08e-5 apart mirrored alone, the audit of 2026-12-06, A4);
  then each face's merged vertices (its edges' paves and what the face stages found), and
  face–face from those alone: the vertices both faces lie on, by their places along their
  planes' line (pointed by the line alone, its largest component positive, so neither the
  operands' order nor a move of the solids whole changes the places, the sessions on
  3681979b, be, and the audit of the ties, 2026-11-22; one place meaning their separation
  lies across the line within the angular tolerance, the solids' own angle, not to
  rounding, a band at the coordinates' size that a move far out widens ten thousand times:
  a hull's corner and a merged vertex 7e-10 along the line and 2.7e-5 across were two
  places in place and one moved to 3e5, cx; a pair at that angle to rounding, or two at
  one position on faces facing opposite ways, refused `at_tolerance`, the pair at the
  angle only where the pieces asked hang on it: taken at one place a pair joins places
  next to each other, asking every pair taken apart asked and more, so it is refused
  where those two ask different pairs of points a piece can end, and every way of taking
  several such pairs gives the same pieces otherwise, find fz, 2026-11-29), a place's points
  not ordered across (`planar_faces.Along.places`: each pair of a place, and each of its
  points with each of the next place's, is a piece asked; ordered across by the faces'
  outward normals summed, which a mirror turns over while the line need not, a box's
  corner was joined to the farther of two vertices at its place in place, a sliver
  refused, and to the nearer mirrored, made, find dv, 2026-11-27; Leo: order-free, the
  slivers such places span refused whichever way the solids lie), and, of faces whose twins the
  operation drops, each segment between two places with another between them that the two lie on
  each other along (`planar_faces.acrossPlaces`, the overlap rules' own question, §9.1's checker;
  asked last, `pave.askAcross`, and none that another piece on either face, itself with room and clear of its limits, leaves no room for), each such piece whose middle is in both (the two faces asked before either
  refuses, outside one settling it whatever the other, `pave.placeInBoth`: a middle outside
  a hull's face and the tolerance to rounding from a wall's edge was no segment the hull
  first and `at_tolerance` the wall first, find dl, 2026-11-22) a section segment of each face it is inside of
  (a gap along a face's boundary is the run of its pave blocks there, OCCT's
  `IsExistingPaveBlock`, found by walking the face's loop from one end either way round,
  the walks one decision (`canonical.either`): a run found clean is the section whatever
  the other walk says, a run past a vertex at the tolerance to rounding refuses only when
  no walk is clean, `pave.alongBoundary`; the walk asked first refused at such a vertex,
  and a mirror turns the loop round: a wall's corner the tolerance to rounding past a
  box's front, the box's bottom along the wall's side, made in place and refused
  mirrored, find fg, 2026-11-28; and that run's edges go into the result with their lines, D28:
  each line must lie on the other face's plane within `xsect` and the edge's gap at the
  block's ends, as the checker holds an edge, else refused `below_feature_size`; a hull's
  edge whose corners reached a box's face by their gaps, its line 2.5e-5 off it, was laid
  in the face as a slit, 2026-11-16; a run of several blocks is imprinted on the other
  face by its blocks, each asked on its own, never by the chord between its ends: a
  box's vertical edge 1.06e-5 from a hull's face at 45° and the hull's vertical edge 1e-5
  off the box's side, 2.5e-5 apart, the chord across the side's corner a run of its
  bottom and vertical edges, cut the hull's face along the chord and the run both, the
  side's strip between the edges left with no twin and no reading, find gj, 2026-11-29). Each face's own pave block between two merged
  vertices on both faces is a piece of where they meet too, decided as a gap is, whatever
  their order along the line (`pave.blocksOnBoth`; OCCT's edge–face common block, a pave
  block on a face, `BOPDS_FaceInfo::PaveBlocksIn`). A piece that is one face's own pave
  block lies on that face's boundary by the paves' record, not measured (`pave.ownBlock`,
  as OCCT places an edge's block on its own faces by topology), and its line is held to
  the other face as any run of a face's boundary is (`runOnPlane`, by its ends' larger gap,
  `incidence.Decider.lineOnPlane`, refused `below_feature_size` past it): a hull's base edge between ends merged onto a box's edge
  by their reach, 2.1e-5 off it, was outside the hull's faces by its middle measured with
  no gap, the box's side was not cut along it, and a difference's pocket met the side
  along that line, made (find dn, 2026-11-24); a plate's edge 2.12e-4 under a hull's
  sloped face at a tolerance of 2e-4, its ends merged onto the face, had left the plate's
  own face the same way and its union was made, then refused by the edge's own gap (bx;
  Leo, 2026-11-24: one decision on every path), and is made since the line is held by its
  ends' gaps, 3.4e-5 to 6.2e-5 where they were merged onto the face (Leo, 2026-12-18,
  the audit of 2026-12-14's O3-d). The vertices on both lie within their
  reach of both planes, not of the planes' line, and at an angle the band of both is that
  reach over the angle's sine wide across the line, so three of them can span a region of
  both faces, which the gaps of one order only walk through. A hull's corner 1.5e-5 off a
  plate's side, its edge along the side's plane and its faces about the corner rising
  from it at 24° and more, left the side uncut along that edge where the corner and
  another edge's crossing of the plate's bottom were one place by the angle, ordered
  across: the side's piece kept with the hull's triangle over part of it, an edge with
  three faces and another with one (find dm, 2026-11-23, a regression of the order by
  the angle, e83d2a0e; mirrored, the order had walked the edge). Cut along it, the side's
  pieces are the hull's faces' twins (classify, OCCT's same-domain faces).
  A pair of faces sharing no merged vertex does not meet, whatever their planes: faces in
  one plane that overlap or touch have a corner of one on the other or edges crossing
  (OCCT takes tangent faces for same-domain ones only by their common parts). Their boxes
  overlapping is the trees' filter, which a rigid move changes, not a meeting: a box's face
  1.5e-4 off a plate's side plane and 2 across it was recorded in one plane with it once
  the operands were turned 0.3 rad, and given its plane (2026-11-16). So the trees' boxes
  reach past every limit they filter for by D27's band (`incidence.Decider.band`), and a
  pair at its limit to rounding is asked, and refused, wherever the boxes' sides lie: an
  edge's box grown by the tolerance and its gap alone left a corner at a gapped edge's
  reach and 2e-14 out, square to the box's side, and a crossing on the corner's other
  edge rounded an ulp out, never asked and made, where turned off the box's sides they
  were refused (`pave.Filler.buildTrees`; the edge matrix's gapped-edge family,
  2026-12-03).
  Two faces whose vertices all lie on the other's plane are coplanar, and so are two
  parallel within the angular tolerance whose merged vertices on both are off one line
  (parallel planes have no line of their own: three points of both off one put the faces
  in one plane where they meet, whatever corners lie off it elsewhere; taken for a line
  they were ordered by the noise of two parallel normals' cross product, and a plate's top
  and a box's bottom a hair off parallel, within `xsect` of each other at three corners of
  where they meet and past it at the fourth, were both kept by the union one on the other,
  2026-11-16). Planes at an angle meet along their own line, each merged vertex on both
  near it whatever its distance from a line through two others (a plate's top and a box's
  side at right angles, one shared vertex 1.8e-4 below the others' line, were taken for one
  plane, 2026-11-16); the angle at the tolerance to rounding is refused (`at_tolerance`).
  Coplanar pairs are recorded, and each
  one's pave blocks inside the other its section segments, whose ends must lie in that
  face's plane within the tolerance and their gaps (where in it is the imprint's), else
  refused `below_feature_size` (a chain's union top moved 7e-5
  onto a box's plane, D28, took a hull's top 1.8e-4 off within the tolerance of its plane
  while its edges inside the hull's top were 2.5e-4 off, 2026-11-15); so is any vertex of
  the face's boundary the paves did not put on the other face's edges whose foot on the
  other's plane lies in it or on its boundary (the vertex's reach), beyond reach of that
  plane: the other's imprint holds the face's boundary there in the plane, whichever way
  its blocks were read (`pave.Filler.heldToPlane`, one rule for both: a hull's corner on a
  union's bottom front edge, 1.5e-5 off the union's front and 3e-5 off a wall's front in
  one plane with it, its foot exactly on the wall's bottom edge, ended two blocks along
  that edge read beside the wall's front by its loops, the tie at its boundary taken by the
  winding; the union's imprint bounded the region through the corner and the wall's
  without it, no twin, `imprint_unmatched`, the locus_solids session on aef0aa4f, ka,
  2026-12-15), and refused
  `below_feature_size` too where a block comes within the tolerance of the face's own
  pave blocks in its plane other than at a merged vertex they share (the pair's height
  apart is dropped there: a plate's edge 2.013e-4 from a corner under a hull's bottom was
  2e-5 from it in the plane and the overlay welded it on, `imprint_unmatched`, the
  nightly 2026-11-18; Leo: refused, not decided again in the plane; so is a block running
  from the end of one imprinted on the face out past its boundary with no merged vertex
  there, the two boundaries passing each other beyond the tolerance: the imprint ends
  inside the face where the other face's imprint has no end (a wall's face 1.8e-5 to
  2.0e-5 off a hull's, turned 1e-6, its edge out past the hull's edge 2.0e-5 from it, dd,
  2026-11-22, `pave.passesOut`; such a block from no imprint leaves both imprints agreeing,
  made; and so is a block from the face's boundary out of it through it, crossing a piece
  of its boundary clearly (each block's ends past the tolerance on either side of the
  other's line, `pave.crossesInPlane`), whatever was imprinted: the face's imprint of the
  other needs it as a section from that vertex and its middle is outside (one out of it
  within the tolerance of its boundary bounds nothing of it and is made: a plate's edge
  along a notch's wall 1.5e-5 off it in the plane, the edge matrix's ba family): two plates' faces in one plane by three merged corners of their
  overlap, the fourth 1.3e-8 past the tolerance, each face's edge across the other out at
  that corner, fe, 2026-11-28); two parallel a hair apart (within
  100 `xsect`, not in one plane) are warned of (`nearly_coplanar`, OCCT's BadPositioning:
  the result has faces that thin). A section piece lies on a face's boundary only when
  the paves put both its ends there (never by its middle's distance alone), and is then
  not imprinted again. A piece with both ends on a face's boundary and its middle within
  reach of it that is no run of the boundary is a chord: across a sliver or a corner of
  the face, in it, or across a notch, beside it and no section of either face. The
  distance cannot tell which, so the face's loops do, by the chord's middle
  (`pave.lies`; OCCT's `IsValidBlockForFaces` classifies a block's middle against each
  face, its band the edges' own tolerance). The loops are the face's as the paves made
  them, through the merged vertices on its edges, the ones the imprint cuts it along
  (`pave.Filler.ringHolds`, the one owner of the reading, counted by the face's one
  crossing count, `in_face.Crossings`; a middle on them to rounding is on the boundary
  and the piece beside the face, `in_face.OnLoops.to_rounding`), never the face's own edges, which a chord's merged ends lie up
  to their reach off: a hull's face's tip 3e-5 past a plate's corner edge, the edge's
  ends merged onto the tip's two edges, one 1.7e-5 outside its edge in the plane, had the
  chord's middle 1.4e-6 outside the face's own loops; the edge was a section of neither
  face, and the hull's fragment over the plate ran on into the tip, inside by its seams
  on the plate and outside by its component's (`unclassified`; the locus_solids smoke on
  82c419e4, kg, 2026-12-16). Every such chord was
  taken for one in the face: a hull's face 1.6 tolerances from the corner of a pocket's
  mouth cut the corner's three edges, the chord between its crossings of the mouth's two
  edges lay over the open mouth 1.5e-5 from one of them, and the piece of the hull's face
  in the pocket had a seam on the face about the mouth that read it inside
  (`unclassified`, the locus session on 0856d7ba, 2026-11-21, bt). A chord beside the
  face by its loops while the face's boundary keeps within reach of it all the way,
  through a vertex the paves kept off the other face, is refused (`below_feature_size`):
  the faces meet there by the tolerance, neither the chord nor the run is where, and the
  vertex is within the tolerance of their section and past it from the other face (a
  hull's face 19° to a plate's bottom, its corner between two on the bottom 2.5e-5 over
  it: the bottom's section left a slit, an edge with three faces; the locus session on
  73d5d8ee, ex, 2026-11-28). Each merged vertex strictly inside a face of the other operand is
  kept (`Paves.touches`), whichever stage found it: a corner of one solid on a face of
  the other, or crossings of its edges merged into one there (a tetrahedron's tip just
  over the tolerance past a box's top, its pocket's apex on the top, 2026-11-17). Pave
  blocks of an edge of each operand between the same
  two merged vertices are the common blocks, a table of their own (one edge of the result,
  on the line of one of its two edges, which the assembly chooses by the result's faces
  along it, `Provenance.blockLines`, as many of each by the finer zone's, then the first
  operand's (the nightly's by, 2026-11-21: two regions of both along a block, a corner
  triangle a sliver on one line only); the operands' contact for the result report). Two
  edges of the operands at an angle share no piece: one found is their crossing stretched
  by the tolerance past the welding distance, and is refused (`alongEachOther`,
  `edge_too_short`). Every edge of one operand holding a piece is asked against every edge
  of the other holding it, all decided before any refusal (at an angle before at the
  angular tolerance to rounding): with one edge of the first operand kept per piece, a
  hull whose apex merged with a plate's top corner, its three edges from there passing the
  plate's bottom corner within reach, had only its upright edge asked against the plate's
  corner edge when it came first (made), and its two edges at 19° too when the plate came
  first (refused; fx, 2026-11-29). A
  piece several edges of one operand hold (a vertex the paves put on two edges of it near
  where they meet) takes the line of theirs lying nearest the planes of the result's faces
  along it (`Provenance.sharedLines`, the least gap, as `simplify.hold` picks a joined
  edge's line), not the edges' order, which a mirror changes: two hull edges 20° apart,
  the piece from their corner to a crossing merged onto both, by the order the line 3e-4
  off the face it bounded, `gap_too_large`, mirrored the other and made (fc, 2026-11-28).
  Two of those lines as near to rounding, not one line to rounding, are a tie, and the
  piece takes the line through its ends (`Provenance.sharedLine`, as `simplify.hold`'s
  tie), refused `at_tolerance` where it does not hold the piece: by the first edge's, the
  operand's numbering, three edges of a union from one corner 0.014 rad apart, alike at
  that corner, gave a piece to a cutter's corner a line rising out of the cutter's bottom
  in place and one in it mirrored, and the next edge joined it mirrored only (hz,
  2026-12-06).
- `imprint.zig`: per face, the overlay of its loops cut at their paves (input 0) and its
  section segments there and back (input 1); each region input 0 winds about is a fragment,
  its cycles read back as merged vertices by their coordinates. A vertex the overlay made
  itself is a crossing the paves missed and is refused (`imprint_unmatched`), never sewn.
  The overlay's weld at its zone is part of the design (Leo, 2026-11-14): the paves decide
  in space at the intersection tolerance, and the weld makes what they leave on a face an
  exact planar map. A walk of the paves' pieces alone (OCCT's WireSplitter, tried that day)
  fails where a section piece runs up to the tolerance outside its face (its middle within
  the tolerance of the boundary), which the overlay drops in its outside region, and where
  pieces nearer than the zone would leave fragments that thin. A later refinement, if finds
  point here: the paves clip sections to their face and snap their ends onto its edges'
  paves, so the set is planar before the overlay sees it.
- `classify.zig`: per fragment a point strictly inside it, the triangle centroid of its
  triangulation (spurs and slits taken out, `triangulate.splitSlits`) furthest from its edges, spurs included (a centroid once
  fell on a slit's tip, where the other operand touched the face); inside a coplanar face
  of the other operand it is `on_same` or `on_opposite` by their outward normals, else
  inside or outside by `point_in_body`; a sample on the other's boundary gives way to the
  next centroid in order of clearance (a sliver one `xsect` wide has its clearest within the
  zone of the face bounding it), then to the centroids of each triangle's thirds, and the
  fragment is `unclassified` only when all are. By contagion (M4's exit, research/truck.md
  §3): fragments of one operand sharing an edge piece the other operand touches nowhere
  but at its ends are one component, classified by its seams, else by every one of its
  fragments' rays, all of which must agree (a disagreement is refused, whichever fragments
  come first: S11; a fragment beyond the other operand's box reads outside with no ray);
  the report counts rays, fragments by contagion and checks (each reading past a
  component's first), and `Options.contagion = false` casts a ray from every fragment.
  The paves put every place where the other's boundary meets a piece on a merged vertex of
  it, and a piece lying on that boundary has both ends on one face of it (the face it lies
  in, or the two faces of the edge it runs along), so a piece whose ends the paves put on
  no one face of the other (`Paves.incidences`; neither end on the other the plainest)
  bounds no region of the other's boundary, as OCCT's builder gathers faces into
  connexity blocks across every edge but the other solid's (`FillIn3DParts`). A fragment
  with no reading of its own (every sample and corner on the other's boundary, no seam
  deciding) takes its component's class, whichever of its fragments read it, and is
  refused only in a component none read: joined only across pieces neither end of which
  lay on the other, a sliver of a plate's side between two of a hull's edges that ran
  from the hull's corner 1.5e-5 behind the side to the side's top edge, across the side's
  plane (no region, `wedgeSide`), was refused for every operation, though its piece of the
  top edge, inside the hull and touching it only at its ends, joined it to the top's
  fragment, read inside (`unclassified`; the locus_solids session on 8536a304, gi,
  2026-11-29).
  A coplanar fragment's first sample on no partner's boundary decides it, read at its
  foot in the partner's plane, the point of the partner's surface the in-face decision
  reads (as `departs` and the overlap rules' `onShell` place a probe): read where it lay,
  in its own face's plane 1.5e-5 off the partner's, a sample of a plate's side past a
  box's edge kept on its line 1.5e-5 from its chord was past the tolerance from the line
  and inside by the chord, and a strip outside the box's side in both imprints was refused
  (`imprint_unmatched`; the locus_solids session on 86fb10ff, hg, 2026-12-04). Since
  2026-11-14 (the 10K fuzz session; Leo): a fragment of the other operand over the same
  pieces is a twin whatever planes the two faces lie in (OCCT's same-domain faces by their
  edges: a strip of a face in the band where another face rising at 26.6° stays within the
  tolerance of it was imprinted alike on both), and a fragment none of whose samples is
  clear of the other's boundary takes its side from the faces about a piece of its
  boundary lying on the other's (OCCT's IsInternalFace: behind the other's face it is a
  section with, read clearly only where the fragment, leaving the piece, is past the
  tolerance of that face while still over it, as OCCT reads a split face at a point
  offset from the section edge past the tolerance (a hull's face leaving a plate's end
  17.5° off it toward the plate's inside, the plate 3 tolerances thick, was never more
  than 1.8e-5 behind the end and read inside though wholly outside: df, 2026-11-22), or
  in the wedge of material between the two faces of the other's edge it
  is a piece of, where a face in the fragment's plane leaves the other face to decide
  beyond the edge, and an edge across the fragment's plane, on its face by reach alone,
  bounds no region of it and reads nothing (its faces cut the plane along their own lines:
  a hull's edge across a plate's side 2.1 tolerances tall at 15.5° read the side's piece
  inside the hull outside, 2026-11-17; where solids of the other touch along the edge, each
  with its edge there, in the material of any of them: a box's back face holding the line
  a hull's edge touched it along, read alone, put a piece inside the hull outside, the
  nightly 2026-11-18); a tetrahedron's tip 2.45e-5 through a face leaves
  a section 8.7e-6 in inradius, a plate's front inside a notch 1.25 tolerances deep a
  triangle 2.5e-5 a side; a spur of the fragment, a piece its loops run there and back,
  decides nothing, the fragment lying on both sides of it, as OCCT's IsInternalFace passes
  over an edge internal to the face: a tetrahedron's edge in the plane of a hull's face,
  from the face's edge to the apex 2.83e-5 inside it, its faces along it one above the
  plane and one below within the tolerance, read the fragment inside along one run and
  outside along the other, cg, 2026-11-22; a section piece's way is the faces' own line,
  as OCCT reads a section edge by its curve, not the chord between its merged vertices,
  and a piece no longer along that line than its two ends reach across it is not clear:
  a piece 5e-5 long at a tolerance of 2e-5 ran across the line and read the noise of its
  vertices' places, cz, de, di, 2026-11-22, `classify.sectionInto`),
  `unclassified` only when no piece decides or two disagree. Since
  2026-11-15 (the M0–M4 review, Leo's order; Hoffmann pp. 86–93, OCCT's builder) the seams
  come first: a fragment with pieces lying clearly on the other operand (along its edges,
  or sections whose middles lie in their faces beyond reach of the faces' boundaries,
  `in_face.placeWithin`) takes its side from them (a face of the other in one plane with
  the fragment's as the paves decided it, `Paves.inOnePlane`, for an edge's wedge as for a
  section: a hull's top 0.8° off a plate's, its edge under the plate's top, was passed over
  by angle and the strip beside it left to a ray, 2026-11-22), clear pieces disagreeing refused
  (`unclassified`), and its component takes it by contagion; only a component with no
  clear seam casts rays, from samples clear of the other's boundary by the intersection
  tolerance, the band within which the paves put points on its faces (a sample between
  the zone and the tolerance off a face is on it to the paves, and a ray from it may
  contradict them); a fragment no such sample of which is clear takes its side from a ray
  from a corner of it the paves put on nothing of the other
  (`classify.byCorner`, OCCT's `ComputeState` by an edge not on the other solid before a
  point inside: a face 0.4° off a box's face, a corner of it its zone off its plane, the
  piece cut off there within the zone of the box's face all over, its corner past the
  tolerance, 2026-11-17), then from the reading of every piece (a fragment within the
  tolerance of the other's boundary all over, its pieces on the other agreeing: OCCT's
  `IsInternalFace` reads a split face by the wedge at its section edge; a hull's face at a
  box's corner, its ridge 4e-5 over the box's bottom and its end on the box's side, its
  seams on the bottom and the side both inside but neither clear, was kept by a ray from a
  sample 1.5e-5 outside the side, cv, 2026-11-22), and last from a ray from samples clear
  by the zone (a sliver between the zone and the tolerance wide beside a face of the
  other, whose pieces say nothing) (a piece along a face's boundary is unclear: there the
  face's neighbour bounds the material too). A section shows no side only of a face in one plane with the
  fragment's as the paves decided it (`Paves.inOnePlane`, the twins' to decide), or when
  the way into the fragment runs along the face to rounding; a face parallel to the
  fragment's within the angular tolerance and not in one plane with it shows its side as
  any other, by the sign of the turn however small (OCCT's `IsInternalFace` reads the
  dihedral to its angular precision, 1e-12). "Parallel" alone passed the seam over and
  left the fragment to a ray: a hull's top at the angular tolerance to a plate's, two of
  its corners 1.8e-4 under the plate's top and on it (the tolerance 2e-4), met it along
  the corners' line, 0.0127 from the planes' own; the strip of the plate's top between
  that line and the plate's edge lies either side of the hull's top, within 2.2e-4 of
  it, a ray from a point 1.4e-4 over it read the strip outside, and the corners' line
  had three faces (`edge_coedge_count`; the session on 6f0faa84, 2026-11-20, bl). The
  turn is the side only where the fragment reaches it: a fragment whose every corner off
  the face's plane (past the paves' rounding) lies on one side of it is on that side,
  whatever the turn (`cornersSide`, for a section's face and an edge's faces alike,
  `faceSide`, a corner the paves put on the face counting as on it, `Paves.onFace`, eu;
  for every face, not only parallel ones and unclear turns: a box's bottom 0.97° off a
  wall's, a triangle of it closed at its tip by a section 70° off the planes' line, read
  by the turn below the wall's bottom with every corner above it, `unclassified`, the
  session on 73d5d8ee, ew, 2026-11-28); with corners either side it crosses the plane, and
  the turn says which way it leaves the piece (a face 1e-9 rad off a box's side, 2e-5
  outside it, turned toward the box but met its plane 2e4 away: read by the turn inside,
  every corner outside, `unclassified`; the ReleaseSafe session on a1444371, ci). At the
  edge of a face of the other in the fragment's plane as the paves decided it, the
  fragment is read in that plane: the edge's other face meets the plane along the edge, so
  past it the turn shows the side, never the corners, which lie off the plane by as much
  as the tolerance (OCCT's `GetFaceOff`, the angles about the edge; a box's side 1e-4
  beyond a hull's face, in one plane with it, read inside by its corners all behind the
  hull's face 18.4° off at its bottom edge, whose plane crossed the side's 3e-4 under the
  edge, and outside at the slanted edge: `unclassified`, the session on 3b5e72da, fh,
  2026-11-29). A
  section's turn is clear only where the fragment leaves the piece past the tolerance of
  the face, the point that far into it inside the fragment as well as over the face
  (`classify.departure`, OCCT's `PointNearEdge`, a point inside the face): a sliver of the
  fragment between the section and its own edge, within the tolerance of the face all
  over, shows the side of nothing beyond the tolerance (a hull's top 0.61° off a plate's,
  a wedge of it 3.7e-5 under the plate's top beside their hinge, read inside where the
  rest lay above and in front of the plate's side; a wall's face beside a plate's end in a
  strip 3.6e-4 wide within 1.5e-4 of it, read outside where the rest lay behind a hull's
  faces: `unclassified`, the sessions on 419c261b, fa and fd, 2026-11-28). Each face of an
  edge's wedge is read alike, one test for every face a seam reads (`classify.departs`): the
  wedge is clear only where the fragment leaves the edge past the tolerance of each of its
  faces while over it, as OCCT reads a face at its point near the edge whatever edge it is
  (a box's side in the plane of a hull's edge, 6° between the edge's faces, where the edge
  pierced another hull's bottom; the union's edges along that bottom ran within reach of
  the edge's first 1.1e-4 across the side's plane, and the fragment behind the bottom, inside
  as its section read, was read outside by the wedge of the two faces alone, the feet of its
  departures behind the bottom and off both: `unclassified`, the session on c3df3d81, fk,
  2026-11-29). Of an operand whose
  solids touch along the piece, the two wedges the fragment leaves between are read, not every
  one (`about_edge.Fans.beside`). The report counts fragments by seam (`by_seam`); rays fell,
  and a union of two 1000-sided prisms took 18% less time.
- `about_edge.zig`: the order of the faces about a piece of an edge, the one owner of it. Each
  operand's wedges of material about a piece (between the two faces of an edge of it, or a
  section's face's two sides), built once from the paves, sorted by their middles (`Fans`): a
  valid solid's wedges share no material, so that is its own order however thin a wedge (a
  knife) or the space between two (a crack). The classification reads a fragment's side by them,
  and the assembly pairs by them the faces about an edge where solids touch (`pair`): the two
  operands' faces merged, each operand's in its own order, each face in the other's material or
  out of it as its class says, a twin with its twin, the dropped as well as the kept; of the
  orders that hold to all that, the one that turns the faces least from their own angles (a
  shortest path), two as near to rounding that pair the faces differently refused
  (`at_tolerance`). Any order that holds pairs every kept face, so a knife, a crack, solids
  apart and voids apart need no rule of their own. There were six, each from a find the last did
  not hold: by the turn alone, a box's bottom 2e-5 over a hull's top, turned 1.8e-17 about their
  edge, came under it (ef, eg); by corners, a hull's face hinged on a plate's end and crossing
  its plane beyond the end was left to its turn, 0.0067 rad into the plate (ha), and two faces of
  one operand along two copies of its edge, 0.0034 rad apart, to theirs (ki); two whose turn is
  past the angular tolerance were never asked (sn, 0.0115 rad); a knife's side told where a face
  was with its other side dropped, and two knives each told of the other (2027-01-01). Each was
  four coedges. OCCT orders them by a point of each face off the edge (`GetFaceOff`) and
  classifies by the same reading (`IsInternalFace`).
  Two fragments over the same pieces are one region only if what lies behind each does too. Where
  one's edge is a knife (or a crack) and its other face lies wholly past the twin's face, the two
  lie past each other and touch: `classify.partTwins` takes the sections about them out of the
  paves and the faces are imprinted again, whole (find 6 of the conditions' audit, 2027-01-01: a
  hull 3.6e-6 thick along a wedge's side, each difference `unclassified`).
  The paves of a merged vertex are kept face by face (`Filler.paved`), so two fans of 256 wedges
  about one line, each two of whose faces meet there, take 7 s, 44 before the record and the lists
  by face: every pair went through every edge at the line's ends (2027-01-01).
- `select.zig`: Mäntylä's table, a coincident face kept once: from `a` where the two faces
  are in one plane (one record, D28, so either copy merges alike), else the copy whose face's
  plane holds the region more closely, a tie to the rounding at the largest coordinate the
  tolerance takes (`canonical.tieToRounding`; to the placement's, a triangle held 7.060e-7
  and 7.049e-7 off a hull's face and a box's side kept the side's copy in place and the
  hull's 3e5 out, a vertex more: find id, 2026-12-07) by the boolean's tie rule
  (`planar_faces.TieFace.beforeAlong`: the inner plane at the region's centroid, read
  along each face's outward normal where the two face alike, though not parallel, then the
  finer zone's, then the first operand's; `Classified.represents`; the first operand's made the result hang on the operands' order
  where the faces are two planes, 2026-11-15). The operands' order is that rule's last
  step only where either copy merges alike (one plane, one record, D28): a twin pair on
  two planes told apart by nothing else (`TieFace.aheadAlong` null) is `tied`, and a
  result keeping its region is refused (D27, `at_tolerance`, `select.run`; a dropped
  region decides nothing and is made), as a coplanar group whose planes tie but by the
  operands' order takes the plane between them or is refused (`Provenance.middleHolds`,
  D28's exception, Leo 2026-12-02): two planes at an angle have no plane between them. A
  hull's face 35° off a box's bottom cut off a triangle of it 2.9e-5 to 4.2e-5 across,
  held 6.124e-6 and 6.000e-6 off at its farthest corner and 1.225e-6 and 1.333e-6 at its
  centroid, each within the largest band (1.42e-7); the first operand's copy kept the
  hull's corner in a notch of the bottom, and the union had a vertex more one way round
  than the other (find jl, the locus_solids nightly on 1b7e0007). A coplanar group's plane is chosen alike, by
  what it moves (D28, 2026-11-16), a tie to the rounding at the largest coordinate the
  tolerance takes, not the placement's (find fl, 2026-11-29), the tie rule's inner plane
  read along the way every candidate plane has a face facing (`TieFace.wayOf`), none
  where they share none or both, so the group is ordered whole (pair by pair, a group with
  faces facing both ways ordered in a circle and the sort took the operands' order: finds
  gc, gd, 2026-11-29), planes it tells apart only by the operands' order and not one
  plane to rounding giving way to the plane between them (`Provenance.middleOf`, D28's
  exception, Leo 2026-12-02; the two farthest apart at the group's centroid, the first
  and the last where all are as far, crossing there: by the farthest alone the first was
  both and two frustums' tops tilted either way about their middle line took the first
  operand's, 2026-12-07), the group every face on a record of its faces (a domain:
  the record replaced for every face it carries, the faceted n-gon probe, 2026-12-09),
  and gives no face of the group
  a plane taking it within the tolerance of a feature of either operand the paves put on
  none of the group's faces (`keepsApart`, find fu, 2026-11-29); a point where an edge
  crosses a face's boundary is on it by construction, not classified again, an edge on
  the line of a side to rounding meeting it only where they overlap (`crossingAlong`,
  coincidence first: an edge 6.6e-5 past a side's end on its line crossed it by the turns
  in place and not mirrored, find hn, 2026-12-05); the features asked are the operands'
  vertices, the edges with no pave on the group, and the crossings the paves made apart
  from it, a vertex's foot over a face where within D27's band of its boundary (find iq,
  2026-12-10: a crossing on an edge with a pave on the group at its other end, its foot on
  the last box's side's top edge to rounding, was asked by none, and the tie's first
  operand's plane, 1e-9 rad off, took it the tolerance to rounding from the side, refused
  by the result's overlap rules one way round and made the other), a foot measured placed
  as the paves place a point in a face (owner: `in_face.placeWithin`, read by
  `Provenance.brought` as by `pave.Filler.placedIn`: on the boundary within the
  tolerance and the point's gap; against the face's own edges to rounding, a block's
  corner in the strip a top's merged fragment reached 7e-7 past its own edge was apart,
  the coplanar box's plane moved the top under it, and the union was refused
  `below_feature_size` in every frame, the inventory of 2026-12-16, item 2; at the reach
  to rounding refused only outside the loops, inside and on the boundary being one answer;
  an operand's vertex read as its merged vertex, point and gap, as the paves read it: two
  apexes merged near a top's edge each read outside it alone); and a plane
  taking a face the tolerance from a feature to within rounding (D27) is refused
  `at_tolerance` where, taken as keeping it apart, it would be chosen in place of the plane
  chosen (find gh, 2026-11-29: the crossing read outside the face in place and on its
  boundary mirrored, a difference refused one way and made the other). Two kept fragments of one operand, of faces facing
  apart, one lying in the other's plane (every corner within its reach) over a point
  inside the other, are refused `below_feature_size` before assembly (Leo, 2026-11-16,
  the fragment rule): the cut left a piece of a band of the operand thinner than the
  tolerance (a ridge under a flat tetrahedron's corner cut off a triangle of its bottom
  within the tolerance of its top), and the result's shell would lie on itself there.
  The corners are one decision, as a face's are in the paves (`canonical.both` over
  `Paves.onPlane`): one clearly off the plane decides it, and only with none off is a
  corner at its reach to rounding refused (D27; refused at the first such corner, a
  hull's side piece with another corner eight tolerances off was refused or made by
  where its loop began, which the operands' order changes: the sessions on ab354a0a, bh),
  and only where the sample is over the other face: corners and sample are one
  conjunction, either clearly false deciding it, as `planar_faces.onPlaneOf` refuses a
  height at its band only where the point is not outside the face (a strip of a turned
  box's side along its edge with the bottom, the tolerance to rounding tall, its normal
  facing the bottom's apart by 1.2e-16, was refused though its sample lay on the bottom's
  boundary; the other way round the other operand's copy of the side was kept, square to
  its faces exactly, and made: find fy, 2026-11-29). Either fragment lying on the other
  decides it (`canonical.either` over the two ways), and a pair at the tolerance is
  refused only once no pair lies clearly, as every check over many pairs refuses
  (`pave`'s `coplanarTogether`, `sectionsApart`, `crossesInPlane`,
  `apartInPlane`, like `commonBlocks`): a pair clearly decided refuses
  `below_feature_size` whatever came before it, so the code does not hang on the order the
  numbering, a face's frame or a mirror gives the pairs (the audit of 2026-12-06, A9, B7).
  Two kept fragments of one operand over the same pieces between merged vertices are one
  region of it, as twins of the two operands are, and are refused alike with no point of
  either needed clear of the other's boundary (a hull's fin cut 8.2e-5 under its tip, its
  two faces one triangle over the cut, wholly within reach of their faces' boundaries:
  the union kept both, a fin of no volume, `edge_coedge_count`; cl, 2026-11-22).
  A needle closes onto a line instead: its edges cross the other operand's face within the
  tolerance of one another, so they are one merged vertex there and one piece from it to the
  tip, each of its faces runs along that piece there and back, and no fragment holds the tip.
  The imprint keeps the pieces two edges of one operand share that no fragment runs along
  (`imprint.Collapsed`), `classify.collapsedSides` reads which side of the other operand each
  is on, and an operation that keeps that side is refused `below_feature_size`, naming the
  needle's edge (`refuseCollapsed`); one that drops it is made, exactly, and so is one whose
  piece is no longer than the minimum feature size (twice the tolerance and its ends' gaps),
  its tip not told from the merged vertex, refused `at_tolerance` at that length to rounding
  (a hull's tip 0.0166 long, 6e-5 thick where a plate's side crossed it: the intersection was
  empty and the plate less the hull had no pocket, with no error; po, 2026-12-29).
- `pipeline.zig`: the kept fragments sewn (one vertex per merged vertex, a flipped
  fragment's loops reversed, coplanar fragments on one interned plane record); an edge
  more than two fragments use, where solids touch along it, is paired by the wedges of
  material about it into one edge per solid (`EdgeSpec.copy`), by the one order of every
  fragment along it, kept and dropped (`about_edge.pair`), a face holding the edge across its
  plane by reach alone among them, read as all are by its bi-normal (normal × tangent, the
  direction into it across the cross-section, as OCCT's `GetFaceDir` reads every face; until
  2027-01-01 such faces were paired apart, plane by plane: a slit 2.5e-5 long at 28° to a box's
  side, 2026-11-17, and finds ce, hu and bz); a shell of negative volume
  a void (`primitives.markVoids`). Shells of one solid touch nowhere (`overlap.Solids`: a
  void the innermost outer shell around a point inside one of its faces): a touch point
  whose face piece and faces about the vertex are of one solid, or where the body touches
  itself inside one solid (`overlap.pinchOf`, the one rule the sweeps refuse by too: a
  vertex whose faces are two fans of one solid, or two edges along one curve of one
  solid), is a pinch and refused (`pinched`); then the
  checker's structural level on the assembled body, so no Euler operator runs on a body it
  fails (a fuzz find: a pinch the paves missed tripped `kef`'s debug check). Then `simplify.zig` (`kef` across edges between faces on one plane record of one
  sense and attribute, asked first of all the faces at once whether those that would be one would as
  one lie on a third folded back over them (`simplify.oneFaces`, by `planar_faces.liesOver`, the
  overlap rules' question put before the faces are made): the faces of such a one are joined two by
  two, those best in one plane first, as the hull joins its triangles (as good or as long to
  rounding are a tie, `canonical.tieToRounding`: read to the last bit, corners out alike were joined
  one way in place and another way turned), and those left apart stay so, as do two that would lie on
  it or not to rounding: apart they are sound either way, and refusing took 126 of 255,428 answers
  that were made before (the review of vc2, 2027-01-01). Asked before the chains of
  edges are joined: a corner a chain then takes away may yet put a fold past the tolerance, and the
  result is refused (open; the review of vc2, 2 of 2,500 drawn). A roof given in triangles, its front falling to its floor along corners 5 zones off one line,
  lost its front's edge to a hole far from it and was refused, find vc2, 2026-12-31; never across an edge with a copy, whose line the touching solid
  needs; spurs, each whole, its far vertex with it unless another shell's edges use it, a
  hole that was a lone slit then a point that goes too (`kvh`, its vertex kept likewise:
  a point of two shells' faces needs only one's boundary, and a slit kept to another
  shell's corner hung on the order the edges went in, 2026-11-18), bridges
  by `kemr` (never an edge with a copy either); `kevJoin` along
  chains of edges through vertices of two line edges, counted over the whole body, each
  chain decided whole (the fewest runs of its edges each held by a line of theirs, found
  exactly by dynamic programming over its vertices, `geometry/runs.zig`, the one
  programme the sketch's cycles take too, §7.5; a closed chain over every start a run
  through its vertex 0 can have, not from its vertex least in coordinates, which a turn
  of the frame moves, audit W's W4 family, 2026-12-07; a sketch's from its first vertex no
  run passes, where it has one, every way round having a vertex there: one programme and not
  one for each start, 2026-12-30; of runs as few, the ones whose lines
  lie nearest the points they hold, the least sum of each run's points off its line, by
  the same programme, so the same runs whichever end the chain is walked from, and two
  ways as near to rounding refused, `at_tolerance`: the last run the longest, the chain's
  own order, followed its edge of least index, which the operands' order and a mirror's
  reversed loops change, and a union kept a vertex 0.11 along a hull's edge one way round
  and another the other way and mirrored, the replays of dj and fn under the sweep of
  ties, 2026-11-30, invisible to an oracle of area and volume, so the solids oracle's
  mirrored replay now asks the counts and every vertex too;
  a run held only to rounding refused, `at_tolerance`, where the count hangs on it: split
  at the vertex farthest from its chord, Douglas–Peucker, which vertex was farther hung
  on a difference the rounding of the placement could not resolve, two vertices 2.9e-11
  apart as far, joined in place and not 3e5 out, finds cd and cm, 2026-11-22; a joined
  edge keeps the vertices it took the place of, `simplify.Absorbed`, and a later pass's
  line must hold them too, so the passes decide a chain once: a second pass joined on a
  line the vertex the first took away lay 2.6e-5 off, find dj, 2026-11-22; a vertex
  ending an edge of the run on the candidate line is on it by the body's record, not
  measured again: a box's corner the paves put on a hull's edge 2.12e-5 off, its gap the
  rest, measured at its reach was at the tolerance to rounding by construction, refused
  one way round and joined by record the other, fb, 2026-11-28; likewise an edge of the
  run on the candidate line is on its faces by its gap, not measured again: its gap
  covers its line's height over their planes with D27's band on the set side
  (`cover.coverEdge`), so measured again with the same band it read the band's edge by
  construction, a hull's edge 2.125e-5 over a box's top 4.26e-14 within a band of
  4.26e-14 on one box's plane and just past it on the other's, the two tops one plane to
  rounding and the group taking the first operand's, refused `at_tolerance` one way
  round and joined the other, io, 2026-12-10; every other point
  measured on the candidate line where that line is known, the span its record carries
  (`Line.known`: a line drawn through two points found, a section's through its two
  merged vertices or the line through a run's ends, `Line.centred`, between those two,
  its origin their middle whichever is numbered first: from the lesser-numbered one the
  band's size at the origin read 2.25 out renumbered and 1.75 as stored, a run's far vertex the tolerance
  less 5.69e-14 off held as stored and at the tolerance renumbered, find kw, 2026-12-20;
  a line given, a model's edge, copied or moved, or the line between two such, everywhere:
  drawn through its piece's few zones the line between was unknown far out, find ve,
  2026-12-31), and off it to their
  rounding times the lever, (|t − t0| + |t − t1|) / (t1 − t0), the bound of a line
  through two points each known to its rounding (`simplify.Known`): a section 4.2e-4
  long down a thin plate's upright edge, taken for a run, held a hull's vertices 0.5 away
  the tolerance less 7e-13 off in place and one 8e-11 past it moved whole 2.2e3 out, its
  direction 3.7e-10 rad off there and the band 2.8e-11, a vertex more, find gg,
  2026-11-29; the span the record's, never the run's vertices on it: a wall's corner
  edge, a box's, cut to 2e-3 by the run and taken as known along those alone, held a
  hull's corner 0.5 below 5.8e-7 inside the tolerance clearly in place and to rounding
  moved whole 3e5 out (a lever of 500), where the run took a section's line instead and
  the area moved 9.1e-6, find gl, 2026-12-02; each run's
  edges put on its line with their ranges by projection, its own line's edge too, the
  join needing them to meet exactly; vertex by vertex the
  joins hung on the numbering, the operands' order, 2026-11-16); `kevMerge` of an edge no
  longer than `2·zone`, the checker's minimum, when neither face is left a sliver, with
  its copies where solids touch along it, every solid's fan at the vertex gone moved
  (`kevMergeCopies`; one copy alone left the other solid's edges at a vertex gone, find
  em, 2026-11-27); once the passes settle, every short edge that stays (a face about it would
  be left a sliver, say) is recorded (`recordSlivers`), and the checker's
  `edge_too_short` on it is refused by design (`TooSmallEdge`), after every fault, never
  taken for one: an intersection a tetrahedron 1e-4 across, its edge from the paves'
  crossing on two of a hull's edges 1.9e-5 along one's line, find ko, 2026-12-17)),
  `compact`, the checker, whose findings are faults (`NotValid`) but for such a recorded
  edge and a face narrower than the zone, which is refused by design (`Degenerate`,
  `sliver_face`, as the builder refuses one; 2026-11-14, the 10K fuzz session): the paves keep features past
  the intersection tolerance distinct, and a cut a distance d from an edge of dihedral
  angle θ leaves end faces of inradius d·sin(θ/2)/(1 + sin(θ/2)), under the zone at a
  right angle until d is 1.2 tolerances. Such a face's sides keep their sources' lines
  (D28), each within the tolerance of its corners, and across it two can cross: its outer
  loop measured by its curves can go either way, and one within the sliver's limit of no
  area has no sense, its face the sliver rule's, not wound backwards (`check.windings`;
  a triangle 2.2e-5 across at its wide end, a side's line 1.3e-5 off the corner it left,
  measured -5.1e-11, `NotValid` before: find gs, 2026-12-03). A hole within its own
  limit, its sides lines and circles, is read by its corners too: where its corners'
  polygon (an arc's segment added) and its curves part in sign, or its corners measure
  nothing to rounding, and its corners' area is within their own limit, its way round is
  the lines' rounding and it is passed (an ellipse's or a spline's side parts the
  readings by its bulge, and corners may lie their gaps off their curves, so those holes
  keep the winding test; a section's triangle 1.2e-5 on its short side, +4.4e-11 by its
  curves and -2.7e-10 by its corners, `NotValid` beside its `edge_too_short` before:
  find kv, 2026-12-19); where both read it backwards it is `loop_winding`, a needle with
  long sides too. A hole so passed counts in its face's area by its curves, off its
  corners' reading by the two areas together, so a face within that of the sliver limit
  is named or passed by how the lines crossed; nothing names a sliver hole by its size
  yet (M5). A warning (`solids_touch`) names each edge where two of the result's solids
  touch along a line.
- The containment table (§7.4 step 0, as built): when the paves find the operands met
  nowhere (no vertex merged or lying on the other, no crossing, no coplanar or cut face
  pair: `Paves.apart`), every face is one whole fragment and each shell is classified once,
  by one vertex against the other operand (`classify.byShell`; a loop of one vertex
  bounds nothing and is left out, as the overlay leaves it), then the same selection,
  assembly and simplification: a box inside another, around it, apart, in a cavity, a
  shell of a multi-shell operand inside. It agrees with the general path (`Options.
  fast_paths = false` runs that alone; a test holds the two to the same counts, shells,
  volume and face map on every operation), and the report says it answered
  (`by_containment`).
- Chains (`pipeline.chain`): the union of all, the first less the rest, the intersection of
  all, as KupCAD's chains and the mesh engine's batch are, at the largest of the operands'
  tolerances from the start. The operands of a union, and what a difference takes away, go in
  groups whose boxes lie clear of each other by twice the minimum feature size
  (`pipeline.Groups`: each into the first group it is clear of), a group's bodies are put side
  by side in one (`topology/beside.zig`), which is their union, and the groups are folded from
  the left, one boolean each until General Fuse (D17); an intersection's operands one by one.
  So two operands near each other may be taken the other way round, and what is made on the way
  may be no solid where the list's own order makes one: a plate less two pockets that meet along
  an edge, before the pocket between them that takes the edge away. A refusal of such groups is
  therefore not the answer: the list is taken again in groups that keep every two near operands
  in the list's order (`Groups.Way.in_order`), and those decide (the review of 2026-12-30: of the lists of
  boxes on a grid, no gap in them, that one boolean at a time makes, the first groups alone
  refused 25 of 4,644).
  Before (2026-12-30), a boolean an operand over the whole of what was made so far: 400 boxes
  apart took 5 s, a plate less 3,600 pockets 15, now 0.04 and 3. The report is composed through the
  steps, each operand's faces followed to the final result's (`FaceMap.operand` its
  index, roles composed, the stronger standing), and a refusal's step (`failed_step`) and
  stage. An empty step goes on (an empty operand answers at once); one operand gives its
  copy. An empty operand's answer, the other operand's copy, and a chain of one are at the
  boolean's tolerance as every answer is (the larger of the operands', or the options'),
  the copy valid there or refused `mixed_tolerance` as the general path takes its
  operands (`pipeline.heldAt`; a copy keeping its own zone answered `a ∪ ∅` and `a ∩ ∅` at
  different zones and ignored the options' tolerance: the audit of 2026-12-06, B2).
- Cuts by a plane (`boolean/trim.zig`): the part on the side the normal points to is the
  solid's intersection with a half-space box, from the plane past the solid's box on every
  other side, as the mesh engine's `TrimByPlane` takes it; a split is the two trims, the
  second by the plane turned round. The box reaches past the solid by its extent and one,
  clamped to half the room the scale guard leaves (`trim.cutterMargin`), so a model inside
  the guard is not refused for the cutter's coordinates (a 6e6 cube at a zone of 1e-5 was,
  its cutter out to 1.2e7: the audit of 2026-12-06, B3). A slant whose box about the solid
  in the plane's frame passes the guard (its corners up to √3 of the solid's size beyond
  the solid's) is cut by the solid's own box in the world, grown as far as the guard
  leaves room, cut by the plane: the hull of its corners beyond the plane and its edges'
  crossings with it (`trim.clippedCutter`), whose coordinates are the grown box's. Only
  there, so every cut the box in the plane's frame makes is made as before.
- Parts (`construct/decompose.zig`): each outer shell with the voids it holds, a void given
  to the innermost outer shell around one of its vertices (`point_in_body` against a face
  index of that shell alone, `FaceIndex.buildShell`); each part what its shells use, geometry
  and tags too, and no more (`topology/extract.zig`). The mesh engine's `Decompose` keeps a void with its solid
  too since Manifold 4.0 (`parity_test.zig` holds the two to the same parts).
- KupCAD's driver (M4's fifth item): `supports(.boolean, .trim_by_plane, .decompose,
  .empty)`; its batch booleans are `chain`; a solid with curved faces in a boolean or a cut
  is refused before the driver by a feature of its own, `curved_boolean`, which the B-Rep
  engine lacks until M5 (as `curved_solid_hull`), so the script's error names it.
- The result report (`pipeline.Report`, research/opengeometry.md §4, filled even when the
  operation fails and sent to the trace as the phase "report" beside the bodies of the
  phases): the operation; its quality, exact or approximate with the largest gap of a
  vertex moved to meet the other operand; whether the operands had coincident faces; the
  contacts, the merged vertices on faces of both operands when no fragment of either lies
  inside the other; each input face's result faces with a role (preserved: whole and
  alone; split; merged: made one with a face of the other operand, lying on it or beside
  it in one plane) and whether reversed (the second operand's inside of a difference),
  followed through `simplify`'s merges and renumbering; and for a refusal `failed_in`,
  the stage it came from (the operands' checks, an interference class, or a later
  phase), the findings of the paves naming their class in their label; the interferences
  each class found (`pave.INTERFERENCES`) and each operand's fragments by class, which
  with the operation name the selection table's rows that decided the result. The result's
  tags follow D14: its table holds both operands' rows, a whole face keeps its tag, a
  piece of a split face a `split` row of it and faces made one a `merged` row, under the
  host's operation number (`Options.tag_op`).
- Refused, each by its own finding: operands with a curved face or edge (M5); and, by
  design (decided 2026-11-13 with the degeneracy corpus, widened 2026-11-14 to every shell
  of one solid, research/manifold-parity.md), a result that touches itself along a line or
  at a point inside one solid (`pinched`, naming the shell): one shell touching itself (a
  pocket meeting a face along an edge of its own, a V groove stopped short of the far side),
  a void touching its outer shell (an octahedron's corners on a cube's faces, cut out; a
  diamond prism's edge on a face) or another void (two corner to corner). Over an area too
  (decided 2026-11-26, find dr): two faces of one solid in one plane, back to back (outward
  normals opposite), covering a region together are the solid touching itself there, a fin
  of no thickness or material on both sides, refused `pinched` by the overlap rules
  (`overlap.backToBack`); two such faces facing the same way, or faces of two solids, lie
  on each other (`faces_intersect`). Where an operation runs the rules on what it made
  because its features come nearer than its minimum feature size (`overlap.nearRules`),
  faces in one plane are that nearness and stay `below_feature_size`, as the boolean's
  operands are refused (a flat tetrahedron, an extruded strip); an operand failing them
  at the boolean's larger tolerance, a pinch too, is `mixed_tolerance`. A shell could hold
  it only with two vertex records at one point, which the model forbids, and a STEP solid
  only as shells that touch, which `brep_with_voids` forbids (OpenCascade read the
  octahedral void as two solids). Solids touching each other are not pinched: they separate
  into shells of their own (a V groove right across leaves two solids touching along its
  bottom line; a solid in another's cavity may touch its floor), as touching unions do.
- The finding codes a boolean gives are closed lists, each with its meaning:
  `pipeline.REFUSALS` (what a valid input can provoke), `WARNINGS`, and `GUARDS` (checks
  of the operands' and the pipeline's own consistency, which no valid input reaches but
  through a fault); a source test holds every code the boolean's files raise to one of
  them. `boolean/coverage_test.zig` (M4's exit, research/opengeometry.md §4) runs the
  corpus and a case per reason and per guard (a guard's case breaks what it guards) and
  fails naming any interference class, selection rule, reason, warning or guard none
  exercised; in KupCAD, every `Feature` the B-Rep engine refuses is refused, by name, for
  some script of the parity test's `BREP_REFUSES`. An operand face covering its plane
  twice is named so (`faces_overlap`) before any region of it is read back. A list of an
  operand or of the result that a walk cannot follow (a cycle longer than its list, a link
  into another one) is `list_corrupt`, every operation's one report of it
  (`diagnostics.corrupt`): the walk knows only that it broke, so it does not name the
  checker's rule (`loop_not_closed` is the checker's, and a section left open's). A refusal where something runs out (`CAPACITY`: more entities than an index
  counts, no clear ray left to classify a point by) stands apart: no input is known to
  provoke one.
- The degeneracy corpus, planar part (`boolean/degeneracy_test.zig`, and its classes with
  closed forms in KupCAD's case rig, compared with the mesh engine; its box configurations
  again in `boolean/corpus_test.zig` as OCCT states its cases, per operation the counts,
  area, volume and largest gap worked out by hand, and the volume identities on every
  case that makes a result): identical boxes, a
  box in a box and in a cavity, faces touching with equal and opposite normals, coplanar
  overlap, an edge on a face and on an edge, a vertex on a face, an edge and a vertex,
  cuts through three corners and along two edges, a knife edge, a mirrored copy, a flush
  pocket, gaps and overlaps of 1e-3 and 1e-6 (within the zone the operands meet face to
  face and the result is exact again, the moved vertices merged away), a knife-edge wedge,
  the V grooves, walls 1e-4 apart (two solids, warned of), operands far off, two
  1000-sided prisms and 64 pegs (the benchmark's: 390 and 480 ms).

### 7.5 The 2D kernel (sketches)

A sketch is a body of planar faces on `z = 0`, bounded by lines and circular arcs (conics
in M5, beside the intersector that makes them, then NURBS), so it reuses the topology, the
overlay engine and the checker. Until then a section whose trace is a conic is refused,
never chorded into a polygon (NOTES §8). Sketch booleans are
the overlay with winding labels, the kept region's boundary pieces along one line or one
circle one edge of the result: straight pieces merge while every piece runs forward along
the edge and every vertex the edge passes stays within the zone of it (D27's band at the
zone: at the tolerance), so the pieces lie within the zone of the edge and no vertex of
the map is left on its other side (held at the last vertex alone, a run of pieces 2e-5 long
about an offset's bevel drifted into an edge an earlier vertex was 1.4 zones off, through
another vertex of its loop; the nightly of 2026-11-19), into the fewest edges, of as few
the ones whose lines lie nearest the vertices they pass, by the dynamic programme of the
boolean's chains (`geometry/runs.zig`, one decision; a count that hangs on a run held to
rounding refused `at_tolerance`; two ways as near to rounding take their middle, D28's
fourth exception, the tie a choice, to the rounding at the largest coordinate the tolerance
takes, `canonical.tieToRounding` (`runs.Stray.tiesWith`): at this placement's band a square
cap's two ways round a 45° corner, whose runs on to the offset lines' far ends put their
strays 6.5e-11 apart, were two ways at (5, 3) and a tie at (1000, −2000), the cap's ends
kept in place and their middles moved, and grown 1.5 with bevels the sheet was 0.041
larger moved: the 2D chain fuzzer's find ik, 2026-12-09; a fine polygon jittered 0.2 of a
step, 859 edges in place, was refused 1e3 out, now refused in place too): a cycle with a vertex
no run passes (a corner of two curves, one the boundary passes again) from it, a cycle
with none (a fine polygon) over every start a run through its first vertex can have, so
neither where the outline starts, nor a mirror, nor the operands' order, nor a quarter turn
of a hull's ring (started at its least point) changes the count (merged greedily from the
cycle's first half-edge, a side whose points lay 0.3, −0.9, −0.3 and −0.9 zones off its
line kept two edges at one start and one at the others, and a hull's side 5 or 6 by
quarter turns: audit W, W1 and W4, 2026-12-07; ways that share no vertex have their vertices
paired where the middles of the pairs hold the pieces between them, the shortest pairs of all
such, `runs.Rounds`: a circle of 1,600 sides shrunk by 1, each corner of whose band has two
vertices, one within the zone of either side, was refused, find se, 2026-12-30; an exactly
regular fine polygon, no pairing of whose ways is shorter than another, is refused), and only while the cycle keeps the
sense its half-edges give it, outer (positive area) or hole, as the overlay reads its own
cycles (an outer cycle the merge would leave of no area, or a hole it would leave of
positive area, keeps its half-edges; a hole merged to no area, a slit, is a hole still, and
a sheet whose boundary runs one stretch of a line or a circle twice, as one edge or as two,
is refused, `refuseStrip` by `sketch/overlap.zig`'s `runTwice`, the curves' records and the
edges' ranges on them: two arcs of one circle, the one ended 1.1 zones off it and the other on
it, were two edges with a region between them in the map that the circle has no room for, and
the sheet and its extrusion passed, find strip6111, 2027-01-01; find qd: a flat
tetrahedron's section, a strip 1.02e-5 to 1.04e-5 across with its ends cut 1.3e-4 rad off
its sides, merged into two edges between one pair of vertices, a hole in no face, where
kept it is a face narrower than the zone, refused `sliver_face`; find hd, 2026-12-04); the
pieces' lines are decided as a set, pieces whose lines may be one taking one line or each
its own whatever order the boundary is walked in (§5.1, `spatial/intern_set.zig`); offset is the sheet united with
(grown) or less (shrunk)
the band its boundary sweeps, each edge's sweep (a rectangle, an annular sector, the pies
about a centre the offset passes; a run of arcs across smooth vertices one sweep, as a seam
decides nothing: swept apart, the ray between two arcs at a seam welded the corner of a
round join's circle to the seam, which a turn moves, find km, 2026-12-17; a run back to
the vertex it left, a whole circle through a pinch, split at the point opposite it, as the
overlay takes a whole circle as two) and each opening corner's join (round, miter, bevel,
square) a simple region the overlay counts as a second input (D25), each cut first to what no
nearer part of the boundary surely holds (`sketch/cells.zig`; below), a distance past the scale
guard's refused `too_large_for_tolerance` before any of it is made and a sheet shrunk past its
reach nothing, but for a bevel's band, which at a cusp leaves a part of the sheet at any distance
and is computed up to the guard (`offset.nothingLeft`), a miter whose reach is
within the zone of the limit within it (a corner exactly at the limit was mitered or capped
by a rounding a turn moved; the fuzzer, 2026-11-18), a corner whose tangents are opposite
within the angular tolerance a cusp, capped (an exact one was, and the sheet moved 2e5 out
and turned met its offset lines 4.1e6 away by the tangents' rounding; dh, 2026-11-22), the
reach the tangents' (`|δ| / cos(θ/2)`), and the reach, the cusp and the offsets' ends the
zone apart (no join) each refused `at_tolerance` within D27's band at the corner's
coordinates (measured to the meeting point with no band, an apex at the limit and the zone
less 3e-11 was mitered in place and capped 3e5 out, the audit of 2026-12-06, D3), a square
cap's end within the zone of its offset's end that end, decided in the join, not by which the
welding saw first (`offset.Band.capEnd`, refused `at_tolerance` within the band; a cap 9.5e-6
past kept as the loop's first vertex fell turned a short edge 16°, 0.07 of area apart grown on
with bevels; if, 2026-12-07), and
the joins at the corners of the region grown, the sheet's own grown and its complement's
shrunk: at a vertex the boundary passes more than once (a touch, D26) each curve arriving
pairs with the next leaving it counter-clockwise, the complement's sector between, not
clockwise as the loops run (`offset.corners`; a hole touching itself where a line was
tangent to a round join, shrunk 1.5 square, took no cap at the touch in place and a cap at
each tip moved 3.6e6 out, where the line crossed the circle by a rounding, two cusps
1.76e-5 apart; fi, 2026-11-29; a touch missing by a few millionths, tilting the line's
pieces by its weld, can leave the caps' sides and the pieces' bands a sliver apart,
refused `edge_too_short`).

**The band's cells** (`sketch/cells.zig`, find sa, 2026-12-30). A side of an outline with teeth
finer than the offset, moved, passes over dozens of other teeth, and all those crossings, as the
square of the points, lie inside the band. A region may leave out any point some other part of
the boundary is nearer to than the region's own element (its edge, corner or circle), if that part
is within the offset: of all the elements the nearest one's region holds the point, the segment to
it meeting the boundary nowhere else and meeting an edge square or a corner between its edges'
normals, and never leaves it out itself. So what is left out never bounds the band, however many
cuts are made, wherever they fall, and no region is asked about another. "Nearer" is by 32 zones,
clear of what the overlay's welds and cuts move. For a sweep of an edge (against another edge, or a
point of an arc) and for a join or the outside of a circle (against a point) the points so left out
are a convex set, so a chord cuts off only such points when every corner it cuts off is one: the
region's farthest corner is asked for the part of the boundary nearest it, the chord runs from the
last such place one way round the region to the last the other way, and so on, sixteen at most.
Neighbours are never asked, so a plain sketch's regions are given whole. A bevel's join holds its
corner's points only up to its chord: nothing farther than the lowest chord of any corner is left
out, so an outline with sharp opening corners keeps its bevelled regions whole. The regions swept
inside a circle are kept whole too: their moved side is hollow, and a chord could pass outside
them. The reflected pie of an arc whose centre the offset passes is a bevel's alone: a point of it
is nearer an end of the arc than it is to the arc through the centre, so the nearest part's region
has it.

A cut is no part of the sketch, so where it lies must decide nothing, nor refuse anything. The first
form of the cells left that to the 32 zones (a review, 2026-12-31): a star of 60 points shrunk to its
middle was refused, every region's cell ending there in a tip, dozens within a few zones of each other;
and a chord's ends half a zone either side of two sides that crossed at a small angle drew each to the
other's place, a hole a zone wide between them. So which regions are cut is settled before the overlay
is given any (`offset.Band.settleCuts`): a chord is *clear* when every edge that comes within two zones
of it does so along a stretch of its own, apart from every other's and from the chord's ends, but for the
edges that end there with it, or straight ones that pass one place of it to rounding at clearly different
angles, one crossing to the overlay too (the sides on one line of a comb's teeth, where another tooth's side
crosses them; `cells.findCrowded`). Every vertex of the overlay on it is then its
crossing with one edge, or its end, and no weld, cut or order has anything else in reach there. A region
with a crowded chord is cut again by a margin four times as wide, three times at most, and then goes in
whole; whole it has longer sides, so the rest are asked again, until all are clear, however often. Whole at
once, a hundred crowded regions of a star's 2,400 crowded their neighbours, and those theirs, until every
one was whole: 24 s and 4 GB for 0.1 s. The band is the same either way, but not what the overlay can
make of it: a whole region may be refused where a cut one is made. About a middle they all go in whole, and the overlay is the one without
cells. It runs once, whichever is chosen.

An outline shrunk past its middle, or a hole grown shut, has no regions made at all. `cells.coversAll`
asks squares of the plane, in quarters, whether every point the outline bounds is surely nearer to it than the
offset; if so the outline goes into the band as it is, all its area covered. An outline of any size is asked:
as long as only those of 16 pieces or more were, a triangle or a ring shrunk past its middle was refused
where its regions met at a limit, outside of it. How far a place is from the outline and whether it is inside
are the sketch's one reading of each (`overlay.InputEdge.distance` and `crossedFrom`: an arc measured where it
runs, the crossings exact), never the side of an arc's chord: a place on a level chord has none, and was read as
outside, so that nothing was left of a drop shrunk by less than it is deep. It judges nothing: where it
cannot tell in a few hundred squares, the regions do. A miter or a square cap may reach past its own
face into the next, so with them only a sheet of one face is asked. What stays slow is an outline of
thousands of points shrunk by most of its size, where the fronts of many neighbours run
nearly parallel and no margin keeps a chord's end clear of the next: the star above, shrunk by 60 of
its 80, takes 0.4 s at 2,400 points and gigabytes at 3,200; shrunk by 78, 1,600 are too many.

What keeps the chords of fine teeth clear, so that nearly every region is cut, is what no longer goes in.
A side two regions share (a sweep's end and its corner's join) is cut by both at the farther one's place
and left out of both (`Band.joinSides`): the copies run opposite ways, and the winding is the same
without them. And at a corner that closes, a tooth's tip shrunk, the sweep of one side is ended along
the other side, bit for bit, as far as that goes, and square to its own from there (`Cell.leanOver`; at a
slot's square corner too, where the other side's far end is the place squared from):
behind it a point is off the sheet, or nearer the other side. Before, the sides of all the teeth ran on
beside each other, tangent to the circle of their tips or roots and a few zones apart, across every chord
there. A bevel's sweeps get no such end, its nearest corner holding only what is nearer than its chord.

OCCT trims the
moved sides by the bisectors between them (`BRepFill_OffsetWire` over `MAT2d`), which decides the
result by a second construction; Clipper keeps every crossing and fills by winding. Here the
overlay still decides everything. A star of 3,200 points shrunk 0.5: 2.5 s, now 0.11 s; of 6,400,
19 s and 0.25 s.

The hull is the exact convex hull of the vertices and the arcs
(`sketch/hull.zig`; the walk of 2026-12-11, after `research/hull-of-arcs.md`, option (a)):
the upper envelope of the elements' support functions over the circle of directions
(Rappaport's hull of discs, Devillers and Golin's envelope), in four steps, each decision in
one place. (1) The elements come from provenance, no number asked: one per circle record,
a run of its convex arcs of outer loops (an arc whose face lies inside its circle; a
concave arc's or a hole's interior is never on the hull), its domain of directions the union
of their ranges, so a seam or a smooth vertex is no end of anything; each vertex a point
whose domain is the circle less the ranges of the chains of arcs it ends (it never competes
with its own arcs, whichever side of their circle its rounding put it; with another chain of
the same circle it competes as with any arc, `Walk.ownChain`: find kd, 2026-12-15, a square's
corner 1.34e-6 outside its circle ending one chain, the circle's next chain 2.9e-5 on, the
corner less the whole circle standing above the gap alone, and where the next chain began the
hull stepped down onto it, a right turn of 2.6°; the walk now takes the corner's tangent to
the next chain, 0.062° past its start), a vertex a run passes through no element; a run's end whose
own vertex lies strictly inside its circle (the exact sign of `|v − c| − r`; a weld puts it
up to the zone in) ends at the arc's own end instead, the circle's point along `v − c` (in
floating point, as a tangent point), a point with the vertex's cone, beside the vertex
(`Walk.addEnds`): the walk holds the circle's height to the run's domain's end, so that
height's point must be an element past it, or what lies between the vertex and the circle
along the end's direction passes unseen (find jj, 2026-12-12: an arc's vertex welded 8.9e-6
inside its circle, a bevel's end 4.6e-6 above it along the arc's end direction and under the
circle; the walk took the bevel's end past the arc, the outline ended the arc at its vertex,
and the hull turned right there by 10.4°); a vertex on or outside its circle holds the
circle's point there (above it within a quarter turn) and needs nothing. (2) D27 before
the walk, on heights: an element whose circle reaches past a larger run's circle by no more
than the zone (a vertex the zone off an arc, a bump √(2rδ) long; a circle touching another
from inside, find ix's) is bound to it, its domain less the run's, at the zone to rounding
refused `at_tolerance`, where its bump lies over the run's arcs or off them: above the
circle at none of the run's domain ends (its height over the circle along each, a tie to
rounding no crossing, `canonical.tieToRounding`, the step a bound element leaves there then a
rounding). One that crosses an end would, less the run's domain, stand above that end alone,
and the hull step down from it onto the arc (find jk, 2026-12-13: a bevel's corner 2.1e-6
outside an arc's circle, 0.0019° before the arc's start and 2.4e-5 from its own end there,
bound to the whole circle, and the hull turned right by 5.07°). It binds then only as a
point of the arcs (`Walk.pointOfArcs`, OCCT's vertex on an edge: by its projection within
the edge's range, else on its end vertex): a vertex that ends no run, outside the circle,
within the zone of the arcs themselves (its height over the circle where its direction from
the centre lies in the run's domain, else its distance to the nearer of the arcs' own ends
on the circle, continuous across an end; at the zone to rounding refused), is no element,
nor a point of the vertices' hull below, the hull short of it by that distance at most;
anything else stays an element and the walk takes its tangent to the run, exactly (the
find's corner: 0.139° into the arc, a segment 1.7e-3 long). A run's end vertex is not
dropped so, its run's end standing on it; then what lies strictly inside the hull of the
vertices is no candidate (exact). (3) The walk, exact, with no window: the current element is the exact
maximum just past the walk's direction; the next event, the earliest counter-clockwise, is
its domain ending or another element overtaking it, at the line supporting both
(`predicates.tangentSign`) or at its own domain's start where it is above already; there the
new current is the maximum just past, by value, then slope, then the larger radius, then
the first element: exact signs of the given numbers, a total order fixed by the geometry, so
a turn changes nothing and a mirror picks the mirror image. Two supporting lines from the
current are never compared with each other (two square roots): each element is above the
current on an arc of directions centred on its greatest lead, and two lines are ordered by
where each element lies on the other's arc (Rappaport's "a small disc passes and falls
behind"). Where every element left is a corner of the vertices' hull defined all round, the next
event is the line to the next corner, and no other element is asked (`Walk.next`, find uw). The
walk closes within a bounded count of events (asserted: not closing is a bug,
not an input). (4) Points last, then D27 on the output: tangent points in floating point, a
run's end's point where its piece starts or ends along that end of its domain, whichever
element's event it is (`Walk.support`; a vertex outside its circle whose domain ended where
its own chain started handed over by its own event, the run started at the circle's point,
and the fill welded the two halfway, where the frame mirrored ended the run at the vertex:
find kd's family) (its own vertex, or the arc's own end where the
vertex lies inside: then a computed corner, which the fill does not weld back to the vertex,
the vertex lying under it and on no side of the hull where the hull turns on there by less
than a quarter turn; a vertex inside by a rounding gives a corner a rounding from it), and an
arc piece whose sagitta over its own
chord (`2r·sin²(Δθ/4)`) is within the zone is that chord, at the zone to rounding refused.
The piece's turn `Δθ` is the walk's: each end's turn from the walk's start, its half turn
exact (`position`), the first piece a whole turn more where it runs on past the start
(`fromStart`); which lap an end is on is the walk's order, never the sign of a rounded
angle. Read as the angle between the ends' normals and wrapped where it came out below 0,
a piece of no turn whose normals rounded a hair the wrong way round (−5.6e-17) was a whole
turn, its sagitta the diameter, and an arc went out with its end 8.9e-16 behind its start:
by its own extent nearly the whole circle, which the overlay now reads as one (`addRun`;
a ring of three arcs hulled twice, find ja's family, the review of 2026-12-15); points
against lines are left to the build's straight runs (D28's fourth exception), as the
hull of points always was. The walk before it (a gift wrap with windows to the rounding at
the largest coordinate, an arc's own vertex taken now on its circle, now as its double, and
arcs left off between their neighbours and the walk taken again) gave another hull in
another frame for every window it had: finds ix, iy, iz, ja and jb, and jd and je on main
(a tangent landing where a circle is touched from inside went inside it, a corner's arc split
by its seam left off in pieces, an arc leaving a vertex at the walk's direction left out in
place, an arc left off between neighbours at one place for a turn of 1e-6).
KupCAD's driver takes a sketch with arcs to it since
2026-12-11 (D24); `query.contours` outputs closed polylines at a
`Resolution` (the mesh engine's polygon: lofts, sweeps) and `query.outlines` the same loops with
their arcs exact (`OutlineArc`: centre, radius, way round, sweep from the edge's range), what the
drawing exporters write as SVG arcs and DXF bulges with no chord matching; measures (area by
Green's theorem on lines and arcs) are exact.

### 7.6 Measures and queries

Bounding box from edge extremes (closed form for circles and ellipses, convex hull for
NURBS), the face's vertex points (a welded vertex lies off its edges' curves by up to its
own gap, and the decisions read a face through its vertices, D28; find kn) and surface
extremes within each face's UV box. Volume and area by the divergence theorem, independent of
any tessellation, each with an estimate of its error. As built (`topology/integrals.zig`, the boxes
in `topology/bbox.zig`, both topology's since 2026-11-17 so that the checker takes the one
measure of what a shell encloses, as `measure/mass.zig` and `markVoids` do; since 2026-12-29 by
integrals along the faces' edges):

*The promise.* A volume is off by at most a millionth of the zone all over the body's faces and
the rounding of its coordinates over them, an area by 1e-12 of itself and that rounding along its
edges; `volume_error` and `area_error` say how much, and a measure that does not come so near, or
is no number, is refused (`limit_exceeded`), never returned. The errors are estimates made to err
high, not proven bounds: rounding is counted in ulps of the largest coordinate, what the quadrature
leaves out is judged by its own rules. `measure/accuracy_test.zig` holds every kind of face to both.
The way a shell is wound (`shellSense`) asks only that its volume is past its error; where it is
not, and not as near as promised either, nobody knows, and every reader says so: `markVoids`
refuses the body, the checker names the shell, or a loop it cannot measure. As near as promised
and within its error, the shell encloses nothing, which the checker names too.

*Where it balances* (`moments`, `measure/mass.zig`'s `centre`; since 2026-12-30, find qg: the script's
`center_of_mass` was the mesh's, half a ring's from 5 to 7 at 3.8427 for 3.8551). A shell's three first
moments are fluxes too, along the same loops in the same walks: with `h` the height along the
shell's thinnest direction `d` and `u`, `v` the ways along two directions square to it, all from the
shell's middle, the fields `h·d` times `u`, times `v` and times `h/2`, whose divergences are `u`, `v`
and `h`. So no other rule measures a solid, and the volume's own sums are the same to the bit
whether the moments are asked or not. A moment is off by at most what the volume may be times the
shell's size, or is refused as the volume is; the centre is then off by the moments' errors and the
volume's at its distance from the middle, over the volume. A body's shells, voids counting against
it, are summed about the first one's middle, so a body far out keeps its digits. A sheet, or a solid
whose volume is within its error, balances nowhere (null).

*The integrals.* Green's theorem takes each face's two integrals along its loops: across a turned
face's turn and an extrusion's height in closed form, along the generator by quadrature, a NURBS
surface by quadrature both ways, and what lies between a planar face's curved edge and its chord in
closed form for conics, by quadrature for splines. The one quadrature, `math/quadrature.zig`, is a
Gauss–Kronrod pair of 10 and 21 points cut at every knot and quarter turn and halved until a piece
and its two halves agree to what is allowed, or differ by no more than rounding. The integrand says
what a rounding does to each of its values, so rounding is told from a corner by its size: by a count
of the halvings that brought nothing, a narrow peak was taken for rounding, an ellipse a ten-thousandth
flat was refused in 590 placements of 600 and 39 inside-out shells of 800 bodies passed the checker
(the review of 2026-12-29). A corner nearer an interval's middle than either half's outermost node
is seen by neither: where both halves are clean and the whole parts from them, a rule is laid across
the middle. By a fixed rule over triangles of the parameter domain, a wall swept from a spline of 40
spans measured 0.1 % off after seconds, and one of 250 spans 3 % (find pf).

*Sharp places are cut at, not looked for*, since no rule sees a peak between its nodes: a conic seen
edge on turns round within a known width of its ends; a rational span's weights hand over at the
corners of the hulls over its Bézier weights' logarithms and over its derivative's numerator's
(`nurbs.weightChanges`), past which its speed falls as a power and is cut 64 times farther each time;
and where a curve turns round or all but stands still, a cusp, its stretch is halved until each piece
is shown to run on. That is asked of the whole piece, not of places on it: its derivative's numerator
is `Σ Bᵢⱼ wᵢwⱼ (Pⱼ − Pᵢ)` over the piece's control points, no share negative, so where its coefficients
go one way and grow slowly from either end the speed is smooth, just outside the piece too
(`nurbs.Curve.runsOn`). Steps on the derivative from a few places found one turn of several in a span,
took two close ones for one and missed one just past a knot, up to 1e5 times the error said off. The
pieces are worked out as they are asked for, so no buffer bounds how many there are. A NURBS surface's
own cusps are not cut at: the rules halve down to them. A place is told by how far it is
from the knot it is near, not by its parameter: weights a trillion apart take a span within a
trillionth of its end. A NURBS surface is summed one span's column after another, row by row, all of
it within one budget for the face, which a cancel empties: a net of 32 × 32 swinging control points
is refused in about a second.

*Images.* An edge without an image is projected; on a periodic surface seventeen places along it
say which turn each point is on, joined to the images either side of it. By its start alone a half
circle about a moved cylinder flipped a turn halfway, and the face measured up to 1.6 times its area.
At a pole every turn is one place, so an edge ending there ends on the turn it comes from; and one
whose places lie on a line of constant `u` or `v` is that line (`Side.forStrips`).

*The field* is the height over the shell's middle plane along the direction it is thinnest in: what
rounding leaves open at an edge counts by the field there, by the distance from a centre a ring's
radius. At a radius of 1e6, a thousandth thick and tilted, a ring measured 7 times its volume
(find pk).

A planar face is the region of its plane its loops bound, closed where a boolean left consecutive
curves a gap apart, with the ribbons from its loops down to that region where an edge
lies off the plane within the tolerance (D28: each face on its source's plane, each edge
on its source's line), so a shell's faces close but for the gaps squared and its volume
is the same about any point (2026-11-14: open, about a centre 50 units from a gapped
corner, a union measured 0.0084 over itself; the 10K fuzz session). Heights over the plane are
taken from the face's own corner, since the plane's origin may lie anywhere on it, and all the
ribbons of a face share one allowance. A curved face is its UV
region with ribbons out from the region's rim to its edges (`rimRibbon`), closed alike
(2026-12-28: a ring 0.01 thick at a radius of 1000, its rims half a zone off their
cylinder, measured 30 % off; find oz). An arc adds its chord's
share and twice the area between the two, `r²(θ − sin θ)` by its series where θ is small
(`curves.segmentTerm`, which the overlay's cycles and the checker's loops take too; its moment
by `integrals.segmentMoment`): by its
centre, the terms are of size r² and cancel down to θ³ (find ll). Genus from
`V − E + F − (L − F) = 2(S − G)` per shell, a vertex once for each fan of faces about it
(`condition.characteristics`). `contains?` is the point-in-body classifier; `ray_cast` intersects the ray with
each face's surface (closed form for quadrics) and keeps hits inside the face's loops;
`min_gap` is a BVH-guided closest-point search over face pairs; `faces(direction, tol)`
returns faces by normal and centroid with their tags.

As built (`query/`, 2026-11-11). `index.zig`: each live face's box grown by the zone and a
BVH over them, built once per body and kept by the host beside its mesh (the driver's
`BrepSolid.index`); `Bvh.querySegment` descends it by slab tests. `in_face.zig`, the one
primitive every query stands on: a point of a face's surface is on the face's boundary
when within the zone of an edge (in space, on the exact curves: `nearestOnEdge`; the
tolerance's decision, `in_face.placeWithin`, reads an arc's distance against a point's
reach with `Decider.onCurve`, and a straight edge as the paves read a vertex on one,
`Decider.onEdgeOrLine`: the segment between its end vertices within the tolerance, the
point's gap and the edge's, or its line between their feet within the point's reach,
`in_face.onBoundaryEdge`; by the line alone a point that is no vertex, a block's or a
piece's middle, under an edge whose ends carry gaps, on it by the segment, read inside the
face where the paves cut it onto the edge, the audit of 2026-12-14, O3-a; within a boolean the
edge is read through its merged ends, as the paves decide it, `in_face.Boundary`,
`pave.Paves.boundaryOf`: by its own ends, up to a zone from the merged ones, an apex was on
a box's top's boundary with no pave of the edge and no touch, the audit of 2026-12-18, A2), else inside when the face's loops wind about its UV, the winding being the angle each coedge's
image sweeps about the point (its pcurve; on a plane its curve projected; on a curved face
without one its curve projected onto the surface), a piece halved until its chord's angle
is certified: the point lies outside a hull of the piece, exactly (`orient2d`), so the piece
lies in a half-plane seen from it. A line's piece is its own hull; a conic's piece (a
circle's or an ellipse's image, an affine image of a circle) of at most a quarter turn lies
in the triangle of its ends and its end tangents' meeting point (each angle is measured the
short way, so a whole and a half off by the same turn agree: a disc's long arc winding
2π − 0.32 about a point inside read −0.32, and the queries' ray missed its caps; the 2D chain
fuzzer, dg, 2026-11-22; and the acceptance that mended it, a piece and its halves all under
a quarter radian, holds for a circle and not for an ellipse 12 to 1, whose piece's ends and
middle lay one way from a point near its end while it went round it, the audit of
2026-11-22). A spline's piece, in one span, lies in the hull of its Bézier points
(`nurbs.Curve.bezierPiece`), its ends the two the angle is measured between: left to that
acceptance longer, one point in twenty by the tip of a thin ellipse given as a spline was on the wrong side
(2027-01-01). Only an edge with no pcurve on a curved face, which no maker leaves, is sampled. A
point no halving puts outside is on the image to rounding: on the boundary.
A construction's straight edge lies on the line through its middle
(`curves.Line.throughMiddle`: `primitives.Builder.straight`, and the interner's own record
of a line asked by two ends), the same line, its direction negated exactly, whichever end
the edge starts at, so an edge's distance, its foot on that line, does not round by the
loop's direction: drawn through the edge's start, a point the reach and a band off a
triangle's side was at the tolerance, and outside with the loop run the other way (the
symmetry audit of 2026-12-10, find E). A line asked alone by `Builder.line` stays drawn
through its first point, where a cylinder's seam's pcurve reads `t = 0`, and a boolean's
edge keeps its source's line wherever its origin lies (D28). A corner evaluated on a line
through the middle is the corner only to rounding, so a face's boundary is read with its
edges' end vertices too (`in_face.boundaryEdgeDistance`: each vertex's ball, as OCCT's
tolerance tube closes round an edge's ends): a ring's corner is on the boundary exactly,
by its vertex.
So no polyline of the boundary stands in for it and
lines, circles, ellipses and NURBS are one case; periodic parameters are moved by whole
periods into the face's box. A planar face whose edges are lines and circles' arcs takes
the same answer from the exact crossing parity of a ray in its plane, one count for
every loop of it a caller reads (`in_face.Crossings`: the face's own, the trees' or a
boolean's merged loops, only how a point on a loop is read the caller's, exactly or to
rounding; M5 entry gate) (`math/ray_crossing.zig`: `orient2d` and `inCircle`, half-open at vertices, an arc by its
sector and its two radii, a point on an edge answered as the point a hair east of it for
every edge alike; a point exactly on a straight edge's image, its ends included, is outside
by an exact test before the parity, whose rules at a vertex and along a level edge read
the loop's direction and the plane's axes, which a mirror turns: a wall's end over a
vertex lying a zone under the face, beyond reach of it in space, was inside in place and
outside mirrored, find dp, 2026-11-26), with no angle per piece: a boolean's paves ask it of every vertex near a
face, and on a 1000-sided face the angles took most of a second (2026-11-13); and the
angle's acceptance by halves is certain for a circle only, not for a thin ellipse, whose
whole and half can both be a turn off about a point near its end (the audit of 2026-11-22),
so the angles are left to faces with elliptic or free-form edges and curved faces. The same
parity is the one "point in a planar loop": the sketch's `contains?` (`sketch/query.zig`,
which cut an arc into pieces with their ends' heights from a sine, a rounding off the
vertices the lines beside it read: a point level with a rounded rectangle's corner, 6 to
its west, was in it) and the checker's hole rule (below) ask it too. `raycast.zig`: the candidates are the meetings of the line
with every face's surface whose box the segment meets, in closed form for planes,
cylinders, cones, spheres and tori (`math/poly.zig`: the roots of the implicit equation
along the line, degree 1, 2 or 4, by derivative isolation and bisection, the parameter
measured from a point of the line near the surface, its centre or its axis so the
coefficients don't cancel: a cone from the line's point nearest its axis, not its apex, which a
slight draft puts 5e6 away, 2026-12-27; a critical point within the zone of the surface is a tangency, marked so
(`Meeting.tangent`) and never a crossing, whatever the cosine there, which is no zero on a
torus or a cone: the equation's critical point is only near the ray's nearest point, and by the
cosine a ray 0.9 zones outside a ring entered it and never left, find mm; a spindle
torus's quartic is zero too on the tube carried on past the axis, no sheet of the surface, so
its roots, as a ring's and a cone's, are the sign changes of the height over the own sheet
between the equation's critical points, `raycast.ProfileLine` and `poly.signChanges`, however
near the two sheets lie, find ml), by
Levenberg–Marquardt and then Newton on `S(u, v) = O + t·d` from a 16 × 16 grid of seeds for
extrusion, revolution and NURBS surfaces, each step held to the face's UV box (past the end of
a clamped curve the surface stands still, and a step that left it never came back: near a
spline wall's end crossings were lost, 31,230 of 180,362 on drawn walls, find pp, 2026-12-29;
`solve.levenbergMarquardt`'s bounds). It is sampled: of two crossings near each other on a sharply bent
wall every seed may end at one, and a grazing pair between seeds may be
missed; a meeting Newton does not bring to rounding is a tangency too. A meeting is kept when in the face or on its boundary. A meeting is on the boundary within
the zone of an edge, or of the side the face is drawn with there (`in_face.meeting`, `drawnSide`):
an edge a boolean kept on its source's line (D28) lies off the plane of one of its faces by its
lift, up to the reach, and that face's loops, which wind about the feet of the edge's vertices on
the plane, end on another line than the edge. The strip between the two is boundary of the solid,
and neither face covers it. It is no wider than two zones, so what lies in it is within the zone of
its one side or its other, and a ray and a point ask both, by one reading: a point's place
(`point_in_body.onBoundary`), a ray's meetings with faces and its passes by edges
(`raycast.edgePass`), and the places a segment comes onto the boundary or off it (`boundaryEnds`).
A ray's nearest place on a circle's edge is in closed form (`distance.segmentArc`, which
`overlap.nearest` measures arcs by too), on an ellipse's by halving, the nearer half first. Until
2026-12-31 both were halved from one end on: the pieces from where the ray comes within the zone
to the nearest were each a little nearer than the one before, so all were asked, down to a bow of
the coordinates' rounding, millions of them on a ring of 1e-4 to 0.04 (one cast up to 2.4 s, find ov).
Wider by the vertices' gaps, both are read half its width off (`Side.reach`).
The face across such an edge runs on past the first one's plane as far as the edge, and a point's
ray that meets that piece from behind stands beside the strip, not in the solid: the meeting says
nothing where the ray passes the edge or its side a gap further (`raycast.runsToEdge`).
Until 2026-12-30 the strip was made up for on the faces instead: a meeting was on the boundary
in the "sliver" between the edge and the line the two faces' planes meet along, and between the
edge's line and its vertices' chord. Between nearly level faces that sliver ran 20 units
over a top 2e-5 under a wall's, and past the solid (a ray touched the boundary 250,000 zones from it,
finds pq and qk; before, points there were retried past the table, find ji); at its end, to
rounding, a ray met one face and not the other, and left a solid it never entered; and a ray
through the strip itself more than the zone from the edge still met nothing (find qk).
OCCT's classifier takes a meeting within the edges' tolerances of a
face's boundary as on it and casts another line (`IntCurvesFace_Intersector`,
`BRepClass3d_SClassifier`): a tube about the edge, as here. For an edge that is no line or a face
that is no plane the drawn side is not read (M5). A point's own place, on the
boundary within the zone, reads its foot by the faces' loops alone, however near an edge the foot
is. Candidates within the zone of one another along the ray are one place (`raycast.onePlace`).
The segment meets nothing between two
places next to each other, so all of it there is on one side of the boundary or on it, and
where all of it is on it the two are one place (at 13° to a face, a segment 3.3e-6 from
the edge two regions touched at met that face 1.4e-5 along from the others, and the place
by the edge, its side on the boundary, was a touch, the fuzzer, 2026-11-18). Halfway between
them says so when it is clear of the boundary; when it is not, the gap is cut where the segment
comes onto the boundary or off it, and each piece asked (`raycast.Sides.along`,
`boundaryEnds`: the crossings with each face's surface moved the zone out and in, and with a
tube of that radius about each edge, in closed form; sampled by a free-form face or edge).
Until 2026-12-28 a meeting was one place too with one on the first's surface within the
intersection tolerance and the faces' largest gap, asked of the two ends: a ray level with a
block's top was at one place from side to side of a slot in it, and the slot solid (find pd),
and halfway alone was asked elsewhere: a ray in by an edge and out through a flat end 1.9 zones
deep was a touch. Past a lifted edge the faces run on beyond each other, and the segment may
meet them the wrong way round, or one of them alone; so the gap is asked between two clean
crossings too, where they disagree about it or one is within the intersection tolerance of the
other's surface, and a clean crossing that has the segment on the other side there than it is
is decided by its sides (`raycast.Sides.together`; a point's ray whose nearest meeting is one of such two says nothing,
`raycast.doubtful`). Crossings so joined that agree with each other and with both sides stay each
where it is. A run of
candidates so joined is an interval along the segment, from its first candidate to its
last (`raycast.Sides.span`, the one measure of where a run lies), and so is a place of several
runs: a segment lying on a
face within the zone meets it along a segment, as OCCT's line–surface intersection
gives one (`IntCurveSurface_IntersectionSegment`), and its every meeting and edge passed
is one place; a place's sides are asked outside it, from its end to the next run's
start and past the last run's end (a vertical ray 8.6e-6 from a small prism's corner,
within the zone of its edge from cap to cap, was one run from the bottom to the top,
its far side sampled halfway from the run's first candidate to the segment's end, on
the edge still, so in: an entry and no exit, find jg, 2026-12-11); a place
that is one candidate strictly inside its face, not tangent, crosses by the sign of its
normal (`raycast.Candidate.isClean`, the one decision of it, a point's classification
asking the same); any other (edge, vertex, tangency) is decided by the segment between it and its neighbours, before the first and past the
last by the segment's own ends, also where the place reaches past them (`Sides.toEnd`: a step from
a start a zone and a half off a cube's edge was in the cube; along a tangent the segment stays within the zone
of a curved face for √(2·r·zone), and a side 16 zones off, or halfway to an end 3.5 zones off
the wall, was on the boundary, a touch counted as an exit, 2026-11-16 and find or2; an end on
the boundary itself leaves it to the normals of the place's faces where they agree), the
difference being the crossing, no
difference a touch reported as an entry and an exit at one distance (as the mesh engine
reports a grazed corner), the entry first, but where both sides are strictly inside (the
line two solids of the body touch along, crossed from one into the other) the exit first,
so the running count of entries less exits stays 0 or 1 (the fuzzer, 2026-11-12).
`point_in_body.zig`: outside the body's box is outside; within the
zone of a face (its foot in the face) or of an edge is the boundary; else a ray from the
point to its foot on one of the six nearest faces (`Bvh.nearest`; along that face's normal, met
squarely, and no farther than four zones past the foot, so that a ray across a comb's slot does not
ask its every tooth), then along a table of twelve skewed directions, and last past each edge near
the point, square to the way to it and along it (`waysPast`: a point a hair past the zone from both
edges of a slot's mouth has nearly every other way within the zone of one), the nearest meeting deciding when it is
clean and alone in its place (`raycast.doubtful`), a ray meeting
nothing being outside, and a refusal with a finding when every ray met
an edge or a tangency first. The loops wind about the vertices' points, which D28 lets lie the
intersection tolerance off their edges' lines: a union's bottom ended up to 1.9e-4
short of a plate's front line, on which its top ended, at a box's corner, and a ray up
between the two met the top alone (find eq, 2026-11-27); the bottom's drawn side is there, and the
ray queries read a face that far past its indexed box (`raycast.readBeyond`). A ray that comes within the body's zone of an edge
before its meeting has met that edge (`passesEdge`, `raycast.edgePasses`, as `cast` reads
a pass): a boolean's edge kept off its faces' surfaces (D28) leaves a crack between them
as wide as its gap, which a ray meeting neither surface slips through (a wedge 2e-5 thick
at its far side, a point past its thin edge between the planes classified inside, find
ep, 2026-11-27). The zone is the body's, never the classification's band, which says only
where the point lies (a boolean's first rays take the intersection tolerance): from a
point a band clear of an edge every ray toward it passes within the band, and a fragment's
sample in a wall 2.1 tolerances thick, a band clear of its edges on both sides to rounding,
left no direction of the table (find gf, 2026-11-29); at the zone the band never fails a
ray at its start (the band is at least the zone) and closes only the directions within
asin(zone/band) of the way to an edge. `distance.zig`: branch and bound over the two meshes'
triangle BVHs (RTCD's triangle and segment distances) keeps every face pair within the
meshes' deviation (twice `chordBow` of the longest triangle side, per mesh) of the
nearest, and each is polished on the exact faces by alternating projection (a face's
nearest point is its surface's foot when that is in the face, else its edges' nearest),
so the gap is the exact geometry's; within the zone it is 0. `faces.zig`: the planar faces
facing a direction within `tol.angle`, farthest first, each with its exact area and area
centroid and its tag (`spreadOf`: its loops' triangles from one corner, each by the exact
cross product of the stored points, and what a curved edge adds beyond its chord as the
volume's integrals take it, `integrals.bulge`; by Green's integral in the plane's frame, a face 1e5 long and 1e-3 wide
had its centroid up to 6,500 zones off, find re; two nearly concentric arcs cancel
still: a ring about 1e8 times longer than wide has it up to 2,992 zones off, what an ulp of
its coordinates does to such a face; a plate's side 1e6 long and 1e-3 wide, turned, 510 zones, all of it
the turn's rounding of its corners: of the corners stored it is the centroid within 1e-4 zones, find qh); the
driver merges the faces at the farthest plane into one handle, as the mesh engine does.
The fuzz chains cast vertical and horizontal rays at every extruded solid: the running
count of crossings stays 0 or 1 and ends 0, and at the ray's midpoint it is the
midpoint's containment.

A polygon's signed area, and so its way round, has one measure, `math/area.zig`: the
shoelace summed about each ring's own first point, with the size of its products (`|u|·|v|`
for each pair of points from the first, turned alike), a sign within 64 ulps of which is
none and refused by a caller that decides by it (D27). Those 64 ulps bound the rounding of
any number of terms, since they are summed compensated (`area.Sum`): added in order, the
sum's own rounding grows with their number, and the 5,600 triangles of a plate's face with
400 twelve-sided holes came to 332.99999999996993 for 333, past the bound, a sound
face the triangulator refused as not simple (find oc, 2026-12-27). The triangulator's area check, the
checker's curved loops' windings, the overlap rules' interior points (`interiorPoints`,
`facePoint`, `pointInside`, the boolean's fragment samples and void owners) and the outline
builders' tests take it; the interior points' copy summed about the frame's origin, which a
plane's frame puts at a plate's corner, and a 1e-3 square 1.2e5 out summed to -3.8e-6 for
+2e-6, was mirrored and had no interior point (the audit of 2026-12-06, G1, G5).
A face's loop's area about its outward normal, a planar loop's arcs exact, is the checker's
(`check.loopArea`), and simplify takes the loop of the largest such area as a face's outer one
when a bridge left by a merge is turned into a hole (`outerFirst`): summed as cross products
of world coordinates, a frame 3e-3 across 3e5 out had an outer loop of no area, kept its hole
first and the boolean refused its own result as wound backwards (C6).

### 7.7 Tessellation

Edges first (SMLib `SmTess`, SolveSpace `triangulate.cpp`, OCCT `BRepMesh`): every edge is
discretized once by `Resolution` (segments per circle, or angle and length limits; a
circle's step is `min(2·acos(1 − d/R), angle)` for chord height `d`) and, for a curve on
two curved faces, by the finer of the two, so adjacent faces share identical boundary
points and the mesh is watertight by construction. A circle of radius `r` is cut into
exactly `Resolution.segmentsFor(r)` equal segments starting at angle 0, and an arc into
the segments of that same grid it covers, rounded outward: the very polygon KupCAD's mesh
engine builds for the same circle (a grid point within the zone of the arc's end is that
end: an arc ending 4.2e-8 before the grid angle where its face's line was tangent to it
ran a chord back along the line, the ring not simple, 2026-11-16). That is the
kernel-parity rule (every parameter means
the same on both engines): a cylinder tessellated by Locus has the vertices Manifold's
cylinder has, so the parity tests' bounding boxes and the viewer's picture agree. Two arcs
of two circle records (one record is one circle, `CurveRef.eql`, as the body's own readers
tell it, never centres and radii within the zone; the audit of 2026-12-14, O1-c)
tangent at a vertex and curving the same way bound a cusp, where chords of the two cross
however fine the grids (the flatter arc's chord dips under the tighter arc); there the
flatter arc also takes a point at each tangent coordinate the tighter arc's points have,
its far vertex too (`edges.matchCusps`, 2026-11-11; the far vertex 2026-11-22: a tighter
arc of one chord, 7e-4 rad of a radius 100 against a flatter radius 1000, had no
interior point to give and the face failed past every doubling, the mesher audit), so
both polylines interpolate ordered depths and cannot cross. An arc may be the flatter at
one cusp and the tighter at another; each tighter arc's list is put in parameter order
before it is read (find gw, 2026-12-03: an arc's points taken at one end, read from its
other, matched nothing there; two circles on one grid through the cusp at one angle gave
first chords on one line at every doubling, a spike pruned and the extrusion's sides left
open). The cusps are matched in vertex order: whether an arc's other cusp has added its
points yet does not change the mesh, since the read walks the tighter arc from its cusp
(2,880 chain rings in every point order, both orders reached, meshed alike). The match goes
on from piece to piece where either circle is split (`onward`, by its record), and a point of
the flatter arc's own grid within the zone of a tangent coordinate moves there: two circles
tangent at a point are one picture at two sizes about it, so their points at one angle, two
seams or two grid points, lie on one line through the cusp, and the first chords were one
line however fine the grid (find nn, 2026-12-30: 17,222 triangles for 84). A point that is
already another tighter arc's stays, and the two are kept beside each other. The points are
measured from the cusp's foot on the flatter circle, not from the vertex, which may lie the zone
off it. A vertex on its circle a part of the zone past the coordinate keeps the point beside it;
one off its circle stands for it (`standsFor`): the chord between them has the direction of the
miss, and crossed a line leaving the vertex back along the arc. A sketch arc across its circle's
seam is two edges from the start (§7.5, D7).

Any other arc's chord may come inside an edge the arc clears: a hole's corner beside a rim, two
circles one within the other, two arcs that leave a vertex at a slight angle, whose chords cross
near it until they turn less than the arcs part by (eight doublings of both for two arcs 1e-3 rad
apart; find qs: a lens turned part of the way was 472,146 triangles in 31 s, and 7,952 in 24 ms
since). A polyline can cross the arc's only where one of its points lies between the arc and its
chord, since a stretch that enters there leaves again across the chord. So where a mesh found
chords crossing, or its caps folded, the arcs of those faces are cut right above every such point,
seen from their own centre, and nowhere else (`mesh/apart.zig`). The edge inside stays as it is. A
place put in may lie so under a third arc, which is cut in its turn: places go outwards from arc to
arc and end. Where the
chords changed a wall or a gap instead, its two faces' arcs are cut over one another's points until no
chord takes more than `walls.SHARE` of the way there: a thin crescent's grids, each about its own
centre, were doubled up to sixteen rounds for it. Matching the two arcs of a vertex alike instead, both at every place of either,
brought places back beside themselves from pair to pair: twelve overlapping circles had 12,600
points on one arc (find sr), and circles through one point up to 158 times their own, some 2e-9
apart, with a mesh that was not closed (find sv). Elsewhere each arc keeps its circle's points. The
first refinement of an arc shorter than a segment of its circle doubles the grid until it cuts the
arc (`segmentsOf`): an arc 14 long of radius 4,900 was one chord at every doubling. Two edges
between the same vertices that are one chord each would be one side of four triangles; the curved
ones are refined (`refineDoubled`).

**The grid's points** (`mesh/within.zig`, find sh, 2026-12-30). A curved face's grid gives points
its polygon holds, and a free-form face's refinement more. They are asked row by row, the edges that
row meets sorted along it, and each point is measured against the edges near it alone. Asking every
edge of every point took half the time of a torus at 1,024 segments a circle (2,097,152 triangles);
the answers are the same, bit for bit.

**Walls** (`mesh/walls.zig`, find qj, 2026-12-30). A face's polygon says nothing of the face beside
it. A wall 14 high and 0.24 thick, turned whole, was two sheets of the same 64 triangles at the
default resolution, a file of no volume, and nothing said so; at 1,024 segments it was 0.45 % too
large, its inner arc still one chord. OCCT checks a face's wires alone
(`BRepMesh_FaceChecker`, `BRepMesh_ModelHealer`) and meshes the same wall to 67 % of its volume at a
deflection of 0.5 and 89 % at 0.1, its status clean. So every two faces whose meshes come near are
asked two rules:

* their meshes neither pass through each other by more than the zone nor lie on one another where
  the faces are farther apart than that;
* the wall between them keeps its thickness within a tenth (`SHARE`), besides what two alike polygons
  lose at any thickness, and the gap beside it is no narrower than by as much. A gap the chords widen
  is let be: it parts the two all the more, by the resolution's own error (find sk: 62 of 298
  parts with thin places had up to six times the triangles for it). This is a mean, by area and thickness, over the
  part near enough for chords of the resolution to tell, not a bound at each place: beside an edge
  where two faces part at no angle the share is the same however fine the mesh, and a wall thin at
  one place of many (an eccentric bush, a ball off the middle of a ball) may lose more than a tenth
  there. Every face of the two surfaces counts together, since a seam cuts no wall in two, and what
  is within the zone counts for nothing.

The thickness is read from each triangle's middle along its normal, on either side to the nearest
face that looks back at it within 45° (`OPPOSED`), so no wall is read through another, and a cap is
no side of a wall with the ring it ends at. A corner at a pole or an apex has no
angle of its own: it takes the middle of its triangle's other two (`tessellate.besidePole`), or a
place read between the corners lies up to half a turn away. Which side of the face's outward normal it is on says
whether it is a wall or a gap (`Kind`). A place where the two surfaces are within the zone of each
other is one place and has no thickness, and across a bore, past the middle of the circle a face
curls round, is no gap: both run to nothing at an axis or a shared corner, where the share of a
thickness is noise and refining never ended (a part turned about an axis 0.069 from it was refused
though 458 triangles hold it).

What breaks a rule is refined in the direction that errs, told by the difference of what the two bow
there: a tube's circles bow alike and stay as they are, and what a chord about the axis lies aside
along the profile is the axis's own (`walls.stand`), or a lens's one side is cut again and again and
the other never. Two faces cut at the same angles about one axis lose nothing to those chords
(`Neighbours.turnAlike`): a crescent 0.008 thick turned 30,000 from its axis errs along its profile
alone, whatever the rounding of its bows about the axis. The resolution asked for is the least a user
gets, and a body whose walls its chords do not thin keeps its mesh.

Which faces to ask is `mesh/neighbours.zig`'s. In space the boxes of faces turned about one axis all
lie in one another, and 400 rings were asked pair by pair; so the faces of one axis are compared in
the half plane beside it, and only those of different axes by their boxes (`complexity_test.zig`
holds the count for rings about one axis). The boxes are along the part's own axis and not the
coordinates' (`walls.Frame`): the triangles of a tall side are as long as it is, and leaning each was
in a thousand others' boxes (find sw, 2026-12-31: 71,204 triangles in 21 s, and 3.2 s since, as
level).

Refining stops after `NEAR_ROUNDS` rounds, or where the next would make far more triangles than
`Budget.triangles_for_walls` (524,288, or four times the resolution's own where that is more), and
`Mesh.walls_off` and a warning then name the worst fault and its faces. Rejected: one angular
grid for the two faces (concentric circles only, and a crescent's are not); a bound from each face's
bow beforehand (it refines every tube and every ball in a ball, which need nothing, and misses an
edge near a face); a share at each triangle (a cusp never passes); refining everything.

Where solids touch, each has mesh vertices of its own at the vertices and along the edges they
share (`Others`, `Builder.idOnEdge`), or one mesh edge is of four triangles. A revolve gives each
solid its own circle where two touch along one, so only a boolean of curved operands (M5) will
make a curved edge two solids hold; its inner points were one for both until 2026-12-30 (find qr).
An STL has no indices: whoever reads it welds the two by place, as they do two cubes'.

Per face: the loops' pcurves, evaluated at the edge points' parameters, become a
UV polygon with holes (a plane's by projection; a degenerate edge, a pole or an apex, its
pcurve's start, so the ring runs along the pole line), scaled to be near-isometric by the
surface's derivative lengths at the middle of its UV box (on a cylinder `u` is radians and
`v` millimetres; without the scaling every triangle is a sliver); triangulated by monotone
partition (BKOS ch. 3, deterministic, holes native), then Lawson flips to a constrained
Delaunay (Lemma 9.4, exact `incircle`, boundary edges never flipped). Before the sweep
the rings' edges are checked for a crossing (two edges each with its ends strictly either
side of the other's line, exact turns; `expectNoCrossing`, OCCT's
`BRepMesh_FaceChecker`, every pair asked as one scan would, in `n log n`: crossings by
Shamos and Hoey's sweep, touches by the status edges within two bands of each point
across, in that sweep and in one a quarter turned, and by the edges ending within two
bands of it; a grid of the edges' boxes made a star's long edges past quadratic, 2026-12-07): the count and the area cannot see
rings that cross so that the region between them is wound twice, which the sweep covers
twice (two arcs leaving a vertex 7° apart, curving the same way, the flatter one's chord
across the other's polyline; the extrusion's cap left a side used once, the 2D chain
fuzzer's find bw, 2026-11-21); touching rings are no crossing, but a point of the rings
inside another of their edges to within rounding (D27's band at the rings' coordinates)
is refused as a touch, the arcs refined (a crescent's outer chord through the inner arc's
top to 2.5e-17, meshed with a triangle of no area in 3D: find cw, 2026-11-22; a fold of
one point's two edges is `foldsBack`'s). A turn folding back onto itself exactly, its two
edges along one line the same way from the point (`Rings.foldsBack`, exact turn and
signs), is two passages along one segment, refused as a bridge's are: when the far end of
one lay inside the other within the band of its end, `insideTo` read it as the ring through
one point twice, which `reweave` never saw twice, and the sweep partitioned the fold by
where the ring was stored, 34 triangles for 15 stored from the tip and made from any other
point (a union's face along a step 3e-5 high, read by the overlap rules, refused in place
and made mirrored, its loop stored from another coedge: find kb, 2026-12-15). After the sweep the
triangles are checked by their count (Euler), their area (against the two sums' own
rounding, 64 ulps of the products they are summed from, not a share of the area: a strip
1e5 long and 0.01 wide, turned 0.3, rounded by more than 1e-9 of its area and was refused
not simple; the audit of 2026-11-22; a triangle's turn by its two products about its third
corner, not by its value, which a sliver's is far below: find dq, 2026-11-26) and their boundary: each ring
edge a side of one triangle, run its ring's way, and of none run the other (a ring's
point on another ring edge, a notch reaching an arc's chord, passes count and area with
triangles across the edge; 2026-11-16); a polygon failing any of them is not simple, and
the tessellator refines the face's curved edges and meshes it again (OCCT's healer refines the
crossing edges alike, of any type): a circle's grid doubled, a free-form edge's certified
spans halved (`chords.halveSpans`), the coarser points kept either way (an elliptic
plate's chord bowed through a square hole 0.005 inside its rim, and only arcs were
refined: the face failed at once; the mesher audit, 2026-11-22). A curved face
(cylinder, cone, sphere, torus; 2026-11-11) then gets interior points: the tensor grid of
its boundary's distinct `u` and `v` values and of the resolution's own parameter lines
around each circular direction (the grid a full circle of that direction's largest radius
gets, from angle 0: the edges' own grid, so a boundary along a circle adds no line), each
candidate inside the polygon and no nearer a ring's edge than a merge tolerance (two edges'
ends agree only to rounding: a seam's end parameter against a circle's pcurve height put
candidates two ulps inside the frustum's top edge, as slivers), inserted into the CDT
(BKOS §9.3: a point in a triangle splits it in three, on a side both triangles in two,
then Lawson flips) and mapped through the surface; a triangle with two corners at one
mesh vertex (along a pole line) is dropped. A cylinder's side gets no interior point and
has the mesh engine's vertices; a hemisphere a latitude-longitude grid with pole fans; a
cone's side a fan to its apex. A free-form edge (an ellipse, a NURBS curve) is cut where
its **certified chords** say (`mesh/chords.zig`, 2026-11-11): a span passes when an
enclosure of it, in a frame along its chord, reaches no farther across the chord than
`Resolution.chordBow(L)`, the sagitta a circle's segment with that chord has at the
resolution (`(L/2)·tan(θ/4)` for the turning `θ` of `min_angle`, or of the coarsest
circle, `2π/MIN_AUTO_SEGMENTS`, when the chord is within `min_length`: the coarser of the
two rules, as a circle is cut), and no farther past either end; else it is halved, the
halves' ends the samples, `MAX_DEPTH` halvings at most and then a refusal with the
finding (a cusp, a loop smaller than the budget). The enclosure of an ellipse's span is
interval arithmetic in the mean-value form (`(P(t) − P(a))·n = (t − a)·P'(ξ)·n`, the
plain form cannot see the cancellation along the chord and never shrinks under the
budget); a NURBS span's is the hull of the Bézier control points of that piece (A5.6,
then de Casteljau), measured on the piece's two halves (an arc's apex control point stands
twice its sagitta off the chord, the halves' once). Every test leaves room for rounding:
the budget less three times an a-priori bound on a point's evaluation error
(`evalRounding`), so a curve too ill-conditioned to certify (weights decades apart) is
refused, not certified by luck (fuzz find, 2026-11-12). A free-form face (an extrusion or a
revolution of such a curve, a NURBS patch) gets the generator's certified chords and the
patch's knots as its grid lines (a revolution's `u` the circle grid of its farthest
radius), then is refined where a link's or a triangle's midpoint on the surface stands
off the mesh by more than `chordBow` of its length (of a refined face half of it a doubling
after the first, since a link between two rings may span two of their steps), `MAX_REFINE_ROUNDS` times at most: the
face test is sampled, the edge certificate is not. Output:
positions, normals, triangles (`f64` inside Locus; the adapter narrows to KupCAD's
`f32`), per-face triangle ranges so KupCAD can colour parts and map a hovered triangle to
its face, **per-edge polylines with the edge's id and regularity** (`Mesh.edges`,
`edge_vertices`) so the viewer can draw the model's true edges (today it infers feature
edges from mesh dihedral angles and misses or invents some) and none of the `g1` ones (the
KupCAD protocol does not carry them yet), and a status per face with why: a face that
fails to triangulate is reported `.failed` with the finding's code, filled leniently (a fan
of its outer loop, so the picture has no hole), and the rest of the mesh is still
delivered (a viewer wants the part it can draw; a boolean, by contrast, fails whole).
Tests assert `CHECK_EDGE_PAIRS` (every edge once forward and once backward), exact
counts for a box, a cylinder, a cone and a torus, outward normals on a sphere, no
degenerate triangles, and the mesh's volume and area against the exact ones within the
chords' share; an elliptic extrusion, a rational-arc extrusion, a spline revolution and
a bilinear saddle the same; the fuzz chains extrude their sheet and hold its mesh to the
same, and a fuzz target shapes random ellipses and NURBS curves and checks each certified
chord densely. The driver's `getMesh` and `numTris` build the mesh at the part's
resolution (`supports(.mesh)` since 2026-11-11), once per part and kept (a body never
changes); a free-form edge no chord certifies refuses the whole mesh, so no export writes
a hole, and so does a `.failed` face (its lenient fan is a picture, not a mesh: an export, a
measure or a count of the part is refused with the face's finding, as OCCT leaves such a
face unmeshed with a failure status; the driver dropped the status and an export wrote
the fan until the mesher audit of 2026-11-22), and so does a `Mesh.walls_off` whose material is not the body's (`What.material`): two faces that
still cross, or a wall not of its thickness, in the finest mesh. A gap narrower than the
body's leaves every wall right, so it is written with a warning and a measure answers. What is wrong with a mesh at hand is `kernel.meshFlaw`'s to say: the
preview keeps the picture and its run warns of the part, an export names the part it refuses, and
a sliver left flat (`spikes_pruned`) is written with a warning. **A bounded provisional mesh** for
the viewer while a part is being edited
(research/solidcraft.md §2, 2026-11-11): `tessellateWithin(body, resolution, Budget)`
caps the interior points per edge (resampled evenly at the cap), per face (the grid
thinned, refinement stopped; a whole mesh too takes fewer of the outline's own lines past
2¹⁸ points of a face, never of the resolution's: edges refined for a neighbour multiply there) and per body (the edges' total, then the faces' share of
what is left), and marks the mesh `provisional` when a cap cut it; a part within the
budget gets its full mesh, unmarked. The driver's `getPreviewMesh` serves the viewer
(`kernel.getPreviewMesh`, the preview frame's GLB): the part's own mesh when it has been
built, else one under `PREVIEW_BUDGET` (32 points per edge, 4096 per face, 2¹⁸ per body),
kept as the part's mesh when whole and as its preview when cut, so a large exact part is a
bounded picture at once rather than a late one (a cache miss, never a late picture); the
frame says `provisional: true` for such a part, and an export always builds the full
mesh. A capped mesh is a picture, not a measure: never exported, never certified. Its walls are
asked as a whole mesh's are, by the chords it has (`Near.sheetOf`), and it is refined for none: a
preview whose walls cross says so, and that the export is refined first.

### 7.8 Local operations (later)

Offsets of planes, cylinders, cones, spheres and tori are exact (move the defining point
or radius; S App. D.12); a solid offset is the offset of every face, re-intersected at the
edges, with convex edges joined by cylinders/spheres (rolling ball) and concave ones by
intersection; shell = body minus its inward offset as a void shell (S p.115).

Fillets and chamfers are built in phases, each a usable release, on one option structure
designed for all of them from the start. The options follow SMLib's four independent
axes (usd-brep `SmApiFillets.h`): the **radius law** (constant; constant distance = a
chamfer; variable), the **cross-section** (circular; later linear or a blend), the
**continuity** (G1; later G2) and the **corner strategy** (round; later bevel). Phase 1
implements one point on each axis and leaves the others as enum values that return
`error.NotImplemented` with the phase that will add them.

- *Phase 1, single convex edge, constant radius*: Stroud's rebate recipe (S p.246–250):
  offset the two adjacent surfaces by `r`, intersect them for the spine of the rolling
  ball, cut the adjacent faces back to the tangency lines, and insert the blend face; where
  the adjacent faces are planes and cylinders the blend surface is exactly a cylinder, a
  torus or a sphere (OCCT `ChFi3d` takes the same exact cases first), otherwise a rolling-
  ball march in `(u1, v1, u2, v2)` with `P1 + r·n1 = P2 + r·n2` (OCCT) fitted within
  `approx`. Ends of the edge meet the neighbouring faces by a straight cut. Refused: a
  radius below `8·zone` (SMLib's limit) or larger than the adjacent faces can take.
- *Phase 2, tangent propagation*: an edge selected for filleting extends along its chain
  of tangent-continuous neighbours (OCCT's *spine*), so a filleted box edge that turns
  into an arc is blended as one stripe.
- *Phase 3, corners*: where two or three filleted edges meet at a vertex, trim the stripes
  against each other and fill the corner with the exact patch when one exists (a sphere
  for three equal radii on a box corner, S p.248's eaves for vertices of more than three
  edges), else a small NURBS patch (F §19 G1 conditions, Coons fill).
- *Phase 4 and beyond*: variable radius along the spine, G2 cross-sections, bevel corners,
  vertex blends. Not scheduled; the option axes keep the door open.

Variable-radius and vertex blends are therefore a roadmap entry, not a non-goal.

### 7.9 Input and output

STEP AP214 writer for every geometry kind (the current writer plus cones, tori, ellipses,
B-spline curves and surfaces, extrusion and revolution surfaces, pcurves optional; a torus's
radii positive, a spindle's a `DEGENERATE_TOROIDAL_SURFACE`, an apple its outer sheet and a
lemon its inner, find mn: OpenCascade reads no `select_outer` and takes the normal against the
standard's, so where its shape healing does not turn it back, as for a disc centred half its
radius past the axis, a lemon comes out of it inside out), one
`MANIFOLD_SOLID_BREP` per outer shell, a `BREP_WITH_VOIDS` for a body of one outer shell
and voids (each void written as the cavity's own shell reversed under an
`ORIENTED_CLOSED_SHELL` of orientation `.F.`, 2026-11-13; a body of several outer shells
and voids is refused, `VoidsInParts`, since which shell holds a void is `decompose`'s
query and io imports no operation: KupCAD's driver writes its parts), vertices
and edges written once (SolveSpace's aliasing), validated by KupCAD's `check:3mf`-style job
with an external reader (`check:step`: OpenCascade's load check list empty, its checker,
face and solid counts, the exact volume, the header's counts; boolean results among the
models since 2026-11-13), and every boolean result Locus's own tests check with its solids
fuzzer's plain run through the same reader (`check:locus-step`, `-Dstep-corpus`; in CI
since 2026-11-14, once one solid's shells touching was refused, P1). The bodies the
fuzzers make never reach that reader, so every solid the oracles pass (the solids
fuzzer's operands, results and cuts, the edge matrix's; not the replays moved, mirrored or
swapped, nor rigid copies: the audit reads topology alone, and with them the solids
fuzzer's plain run took 28% longer, without them 13%) and every solid the sketch fuzzer extrudes is written in
memory and its text audited against the body (io/step_audit_test.zig, 2026-12-09,
research/vcad-foundations.md idea 8): every reference resolved and every entity past the
header's referenced, each EDGE_CURVE used by two ORIENTED_EDGEs of one CLOSED_SHELL, once
each way, every vertex an edge's end, every loop closed, a void under orientation `.F.`,
the counts the body's; a violation fails the run with its `replay:` line. Numbers are written
at full `f64` precision (the shortest text that reads back to the same double, Zig's
`{d}`), never rounded: the present writer prints radii with six decimals, which is a
0.1 µm error on every circle and makes a "lossless" export lossy. The file's
`UNCERTAINTY_MEASURE_WITH_UNIT` is the checker's allowance, the bodies' largest `xsect` plus the exchange error bound below (2026-11-14; it was the `zone`, less than a valid vertex may lie off its curve). The writer returns a **report**
beside the text (`writeReported`, 2026-11-09, research/opengeometry.md §2): the counts
of solids, shells, faces, edges, vertices, degenerate edges left out, B-spline curves and
surfaces, entities and bytes, and an exchange error bound (the largest recorded gap, plus
the frames' departure from orthonormal, plus 64 ulp of the largest coordinate), the same
counts and bound written into the file's `FILE_DESCRIPTION` so a reader can compare them
with what it finds (`check:step` does); the driver sends the report to the trace as the
export's one phase. STEP export is what KupCAD's users need first, on wasm too, and is
why the writer is in M1. A body JSON format
that is a straight dump of the arenas (usd-brep's `BrepArray` layout: per-table arrays,
counts, first-is-outer) replaces the fixture format and is the debugging snapshot. STEP
reading is scheduled only once the kernel is in good shape (after M7): it is the one place
a normalizer (weld vertices, drop degenerate faces, split seamed faces, insert pole
edges) runs, and it needs the booleans and checker mature enough to tell a bad import from
a kernel bug. A reader treats the file as hostile: every count, degree and index it reads
is bounded by `Limits` before any allocation (SMLib's unchecked degree fields were a
crash), and the reader is fuzzed like KupCAD's importers.

---

## 8. Attributes and naming

A `tag: u32` per face, edge and vertex indexes a side table `tags[]` of `{op: u32, source:
EntityRef}`; a boolean's new edge gets the pair of source face tags, a split face its
parent's tag, a merged face the union (S p.262–270). Each operation returns a change log
(entities added, removed, split from what) so a host can map selections across a rebuild —
the "bulletin board" (S p.262). Locus guarantees stability of tags, not of indices:
`compact()` renumbers freely. Materials are KupCAD's business; Locus stores a `u32`
attribute per face through the same mechanism.

Rows are added in order, so a row's parents are tags made before it: one rule
(`tags.Row.parentsBefore`), asserted where a row is added (`Table.add`, a boolean's
adopted rows) and checked where one is read (`body_json.load` refuses a row naming itself
or a parent past it as malformed). It keeps every walk up the table (`descendsFrom`,
`nameOf`) finite and in range; before it a file could send one round for ever or past the
rows (audit G2, 2026-12-06). A split's and a merge's parents are tagged, as the table makes
them; a pair's may be untagged. `descendsFrom` visits each row between the two tags once,
marking from the descendant down (nothing before the ancestor reaches it), linear in the
rows: following both parents of every merge and pair again for each path was exponential
in a valid table whose merges reuse earlier rows, and a file holding one could hang a host
(found fixing G2; the JSON reader's fuzz target walks it now).

A body's tags resolve in its own table: an operation that hands an entity a tag from its
input carries the rows with it. A move copies the body and its table (`Body.clone`); the
boolean adopts both operands' rows, the second's moved past the first's (`adoptTags`); a
sweep starts the solid's table as a copy of the sheet's (`sweep.keepSheetTags`), since its
caps take the sheet face's tag. Before that copy the swept solid's table was empty and its
caps' tag named no row: read in place it indexed past the table, written as JSON it was
refused as malformed on reading back, and as a boolean's first operand it named the second
operand's first row, a face of the other solid (found by the tag-stability tests,
`boolean/tags_test.zig`, 2026-12-09). The sides stay untagged and both caps share the
face's tag until M7 names them by profile entity.

As built (2026-11-12): `Face.attribute`, 0 for none, passive data Locus never reads (Stroud's
rule for it: copy on split, keep both on merge). It goes with the face wherever the face goes:
a clone or a move (the body copied index for index), a face's split (`mef`, and `mfkrh` making
a ring a face), a sweep (a sheet face's caps and sides take its attribute), the body JSON (a
file without the field reads as 0). M4's simplify merges two faces only when their attributes
agree, so a red face and a blue one on one plane stay two. KupCAD stores its material slot
there (`kernel.materialSlot`), and its driver writes the slot as each mesh vertex's fourth
property, a vertex shared by faces of different materials split into one per material, as
Manifold's meshes carry it.

---

## 9. Validity and testing

### 9.1 The checker

`check.run(body, level) → []Finding{rule, entity, measured, threshold}` is a pure function
(SMLib's `AssertValid` mutates caches; ours must not). Rules in order, stopping at the
first structural failure so geometric rules never read a corrupt graph (ACIS order, S
p.459–470):

*Structural*: every index in range; `next/prev` reciprocal; every loop closes with its
coedge count; coedge.loop agrees; `partner` reciprocal and opposite; an edge has one or two
coedges (two in a closed shell); a vertex's `coedge` leaves it, and
a vertex an edge uses names one; first loop of a face is the
outer one; each face in exactly one shell; every live shell, loop, coedge and edge reached
by the walk from the body's shell list through faces and loops (`unreached`, as OCCT's
`BRepCheck` walks a shape from its top down: every other rule walks that way, and live
coedges in a cycle of their own, naming a loop that never reached them, with their own
edges, passed every rule, the audit of 2026-12-06, E4), and every live vertex as a reached
loop's lone vertex or an end of a reached edge (a vertex in no edge or loop passed, item
10); every shell's kind one its body's holds (`shell_kind_disagrees`: a solid's
outer or void, a sheet's a sheet, §5.2; the closed-shell rules skip a shell by its own kind
while the consumers read the body's, and a box without its top, its shell marked a sheet's,
passed as a solid, the audit of 2026-12-06, E5); shells connected; `V − E + F − (L − F) = 2(S −
G)` with `G` a whole number ≥ 0 per shell; flagged degenerate edges have `start == end`,
no other edge does.
*Orientation*: adjacent faces agree (the two coedges of each edge are opposite);
outer loops counter-clockwise and holes clockwise in UV (a planar loop by its area as the
sliver rule measures it, every curved side's share exact, `check.loopMeasure`; by its samples' polygon
an arc of 180° in one edge beside one in two, a C ring 0.3 wide, read as wound backwards,
`loop_winding`, the audit of 2026-11-22; a curved face's loop by its samples in UV); `same_sense` consistent with the
outward normal by one ray test per shell, and the cheap cross-check that the signed
volume (divergence theorem, `integrals.shellSense`: the measure `mass` takes, as
`markVoids` takes it, no sign where it is within its own error) is positive for an outer shell and negative for a void; one whose faces enclose nothing is
neither, and named `below_feature_size` (one without area too is a body mid-construction, a
vertex or spurs, and passed). So is one whose volume of the wrong sign is no more than faces
within the zone of their corners put into it, a third of the zone over their area
(`integrals.Enclosed.withinFaces`): how it is wound cannot be told (2026-12-31, find on: one
tetrahedron in a hundred under two zones high, wound outward, was `shell_inside_out`). The checker's own fans
from a point of each face's UV box swept, over an L-shaped face across a whole plate,
its corners within the zone of its plane but 1e-4 apart in height, area whose heights did
not cancel, and a sound wall measured inside out (the 10K session on c3a83ee8).
*Geometric*: every live record's frame, a circle's or an ellipse's axes, a line's or an
extrusion's direction unit and orthogonal to 64 ulps (`not_orthonormal`,
`geometry.orthonormal`, the one rule the JSON reader holds every record to as well: a box
whose planes had no normal put every vertex on them, loaded, passed and measured a volume of
0, the audit of 2026-12-06, G3; `Frame.init` takes a reference direction square to the
axis itself, as OCCT's `gp_Ax2` does, its part along the axis removed, so every producer's
frame keeps the rule: a hull's thin triangle's edge against the normal crossed from it was
375 ulps off); an edge flagged a seam, smooth across, exactly where its two faces lie on one
curved surface record, one way out (`seam_flag`, `smooth.isSeam`: the rules below leave a
seam out); vertex points on their edges' curves within `xsect`, and an edge's range ending
at its vertices' feet along the curve, but for the gaps recorded and the rounding
(`endsAtVertices`; find sa, 2026-12-27: within `xsect` along it too, an arc cut the zone
short of its vertex passed and the faces swept from the two were open there; asked last, so
a body with a fault of its own is named for that; the rounding the largest of any place the
tolerance takes, `canonical.largestBand`, for an end carries what it was rounded at where it was made
and wherever the body was since, and by the body's size a solid turned about an axis named
1000 along it, or moved out and back, was refused); edge curves on both
adjacent surfaces within `xsect` and the gap, and no farther off them than was recorded of the
edge (`Edge.off_face`, §6) and that same rounding (`check.offFace`; 2026-12-29, the sister of the
rule for its ends, asked last as it is: within `xsect` alone a side taken for a cylinder with its
rims half a zone off it passed, finds sa, rb, og and oz, each found by its volume); pcurves lift onto their edges within `approx`, tested at
a fixed number of samples along the edge (OCCT uses 23); `t0 < t1` inside the curve's
domain; edge length > `δ`; a planar face's area more than `zone` times half its
perimeter (`sliver_face`, a verdict as the edge length's is, `check.sliverVerdict`: its width, the area over half its perimeter, the zone to rounding at the body's size is `at_tolerance`, D27, and the windings read the same one; by the plain comparison a triangle the zone wide was made in 120 of 240 turns, and a disc of a radius of one zone and an ulp refused by its seam's place, finds nr and no, 2026-12-27; on the polygon `integrals.planarFace` measures a face's area on, each curve from its own start to its own end and a straight step across each gap, D28, the same whichever way the loop runs and so for a mirror image, 2026-11-22: walked from each curve's start and never its end, the measure went by the face's handedness; no strip narrower than the zone, nor a face a couple of zones
across; 2026-11-14, as SMLib and ACIS measure it; an arc's share of area and perimeter
exact, its circular segment and length, `check.loopMeasure`: sampled, they went by
how many edges an arc was cut into, and a lune at 1.015 of the limit was refused or made
by where its circle's seam fell, batch E's probe, cs, 2026-11-22; a boolean whose result has one refuses
it by design, §7.4; a face of no area, a lamina or a spur mid-construction, neither a sliver
nor wound either way, is one whose area is within its sum's rounding, 64 ulps of the products
it is summed from, not under the parametric tolerance squared, which a body's scale does not
change: scaled by 1e-3, a sliver 1e-3 long and 1.5e-8 high passed the rule, the audit of
2026-11-22; a curve sampled at its edge's own parameters, a coedge against the edge taking
them from its end down, so an edge's two coedges walk one polygon and a slit, a loop running
an edge there and back where two solids touch along a line, bounds no area but its sum's
rounding: each coedge stepping from its own start, a slit 3.7e5 out read as a hole of 7e-15
wound backwards, find fr, 2026-11-29); no two vertices within `zone` of each
other (at it to rounding `at_tolerance`, D27, as the length and width rules read theirs, find
ri; a section's sheet reads these bands at its solid's size, `check.runFrom`); UV boxes inside
the surface domain without wrap, past its ends by no more than twice the zone along the surface
(`outsideDomain`, §5.4); every pcurve inside its face's UV
box and joining the one before it (OpenGeometry's rules, below; of level 2 until find nd,
2026-12-26: a leaning disc whose side's pcurves ran a turn past their box was made and
measured 4.18879 for 3.14159, and level 1 is what a made solid is held to; asked last, of a
body the level's other rules find nothing in but sizes, so what they name comes first); gaps
ordered vertex ≥ edge ≥ face.
*Global* (slow, level 2): faces of a shell do not intersect except along shared edges
(the intersector run over face pairs; for a sheet, since 2026-11-12, `sketch/overlap.zig`:
the sheet overlaid with itself winds once about every region of it, and makes no point
past the sheet's own vertices, its edges meeting only there, and no two of its edges, nor an
edge's two coedges, run along one stretch of a line or a circle longer than the zone
(`overlap.runTwice`, asked of the records since the map may hold a region between two such,
find strip6111) (a touch at a point the overlay
cuts a whole circle at is one it made, `Overlay.pointsMade`; `not_simple`, since
2026-11-16: OCCT's `BOPAlgo_CheckerSI` in 2D, the overlay's own decisions asked of one
sheet, never a second nearness test, which would take the √(2·r·zone) a tangent arc
stays by a side, or `zone / sin θ` at an acute corner, for a fault), a rule beside the
overlay since the checker imports no operation (§4), run where sheets are graded, the
fuzzer's chains and the sketch tests, and the gate of a sheet taken from outside the
kernel (`body_json.load`, an importer) before any operation or the mesher reads it; the
kernel's own sheets are made by the overlay and are not run through it again (Leo,
2026-11-16; no host path loads a sheet's structure today, the JSON reader's fuzz target
grades every sheet it loads; an arc is split at its circle's seam as the sheet is built,
after the overlay (D7), so a seam vertex is the one feature of a made sheet no operation
decided, and the rule refuses one the zone from a line to rounding, `at_tolerance`, which
the chain fuzzer takes on a step of a chain moved whole alone, `expectMovedStep`: a round
join's arc turned at the angular tolerance had its seam on it the zone from a line less
6.3e-16, the region the same and in place no seam there, an at-band frame difference,
M5's, find ig, 2026-12-07; since the operands' seams decide nothing in the overlay, §7.3,
find ig's sheet is made and passes the rule in every frame, 2026-12-09); for solids with planar faces, since 2026-11-12,
`query/overlap.zig` (of curved faces only two on one surface record that both hold the middle of
what their boxes of its parameters share, `coverTogether`, since 2027-01-01): two faces meet only on both their boundaries (what they share, by
`intersect/planar_faces.zig`, within `xsect` of an edge of each, a piece a gap between
crossings in both faces, a gap outside a face by its loops in it only where it keeps within
`xsect` of the face's boundary all along, not where its middle does (`planar_faces.keepsWithin`:
a hull's face across the mouth between a thin wall's slot and a pocket, 6e-5 between two
vertices it shares with a union's front, the gap's middle 1.5e-5 from an edge whose line a
merge had left off its end vertex and 5e-6 of the gap beyond reach of every edge, read
touching the front along the gap, `pinched` on a union the boolean made with no section
there, find gz, 2026-12-03; a notch the tolerance wide, its mouth within reach of its sides
all along, stays a pinch; a part of the gap nearer one end, vertex or straight edge than
anything else settled at once, not halved down to the band: a gap 1.03 long at a
triangle's edge's reach to rounding all along, 1e3 out, was 1e10 parts, a hang, find hc,
2026-12-04, and any other part by how high it rises off each part of the boundary, in closed form
(`query/beside.zig`: `keeps`, the owner of "is this line or arc within a limit of these
features all along it"): a gap past a round hole whose crest is the tolerance from it, flat
there, was halved down to the band as well while a curved edge was read by its bound alone, a
lens turned about an axis that never ended, 2027-01-01), the crossings at one place along the faces' line not ordered
across it, every pair of a place and each of its crossings with each of the next place's
asked, a place with none in both faces passed over where the gap lies in both all along it
(`planar_faces.gapInBoth`), as the paves ask their merged vertices, and past the next place each
two of the points shared, where those lie off one line by half of `xsect` or more
(`planar_faces.acrossPlaces`, the one owner for the rules and the paves: two planes a little past
the angular tolerance are within `xsect` of each other over a strip a hundred zones wide, and
where the boundary two faces share bends in it, each gap between neighbours is that boundary while
the segment past the bend runs over both: a roof with its front's corners 5 zones off one line lay
on its floor and passed, and a block taken from a solid with a slant along its bent front left the
slant over the block's top, find vc, 2026-12-31. A piece where its middle is inside both past
reach of their boundaries, no other shared point is within `xsect` of it in either plane
(`planar_faces.passesNear`; the rules pass over one only where its middle is within reach of a boundary in the
face's plane too, `planar_faces.narrow`: corners crowded towards one end, each near the segment from the one before
it, hid a front 3.9 tolerances over the floor), and all of it is in both: by the middle alone a comb sharpened along uneven tips,
sound, was refused from tip to tip over its gaps. Clear at the middle, so one bend near an end of a
segment passes to about twice the reach (open; the review of vc). In the paves only of faces whose twins the
operation drops: of two facing the other way one bounds the result cut or not, and the choice of
its plane can tie but by the operands' order, find jl), and an edge lying over the
other face within `xsect` crosses its boundary where it passes over it (`planar_faces.passings`:
a ridge 1.99 zones over a flat of two triangles was made, over one refused) (`planar_faces.Along.places`: ordered across
by the outward normals summed, which a mirror turns over while the line need not, a hull's
apex beside a box's corner 8.7e-5 across the line was joined along the hull's edge in
place and straight past it mirrored, a gap inside both faces, find fo, 2026-11-29; at one
place by the separation's whole component square to the line, not its component along
the normals' cross alone, by which two corners apart only along the normals' sum were at
the angle to rounding; a pair at the angle to rounding refused only where a pair of
crossings in both faces is asked one way and not the other: a plate's upright corner
edge on a hull's face at 45°, its ends apart across that face's line with another
plate's side by the side's turn, the angular tolerance's own angle, was refused on a
union the boolean made, every crossing of the two faces outside the side, find fz,
2026-11-29), an edge's end within `xsect` and its gap of the other's plane
being its crossing there, as the boolean's vertex–face has it (a vertex of the face itself
on it, plane and boundary, by record, `planar_faces.VertexOf`, never measured: a result's
vertex whose gap covered its edges' lines to D27's band, `cover.coverLine`, lay on its own
face's boundary at its reach to rounding by construction and was refused `at_tolerance`,
the session on 4e969adf, eh; a mark kept for several within the zone of each other
along the line with each face's vertex among them, `planar_faces.Vertices`, so no order
along the line, which a mirror turns over, picks the one read by record, the audit of
2026-12-06/07's C7; and a segment between the two ends of one of its straight
edges, that edge, on its boundary by record, `planar_faces.placeAt`, as the paves' own
block: a piece's middle, find es, and the middle of a gap the pieces are cut from, a
result's edge on its source's line the tolerance less 2.8e-14 off its ends' chord, at the
boundary to rounding moved whole to 2.2e3 and refused `at_tolerance` on a result the
boolean made, find fw, 2026-11-29), measured at the vertex, not
at its curve's end (which lies off the vertex by the gap: a hull's edge ending 3.1e-5 over
a slot's bottom, its line 2.4e-5, touched it by the gap twice, 2026-11-15), else its
curve's crossings in its range, and an edge lying in that plane when both its ends are
on it so, a curved one's curve between them within its reach too, as a section takes a
line (not by the edge's reach, the larger end gap's, at both ends: a section's end with
no gap was on a wall's far side by its other end's gap, 2026-11-14, and a needle's end
with none, 2.6e-5 off its other face's plane, lay in it, the two faces in one plane,
2026-11-15); coplanar faces cover no
region together, by the overlay of the two in the plane that holds both, the one the other
face lies in (`planar_faces.Holder`), not the first face's: a narrow face lies in a plane
it stands at an angle to, and the other face, flattened into the narrow face's own plane,
covered it, so the rule's verdict on a narrow face folded within the zone of its
neighbour's edge went by which face came first, 2026-11-21, bu; read in every plane that
holds both and with either face first, the readings alike or the pair refused
`at_tolerance` (two faces of one plane took the first's plane and order by the faces'
numbers, which the operands' order changes, and curves the zone apart to rounding were
read so one way round and not the other, finds hi and hr, 2026-12-05); the face past such a fold,
its edge at the fold's far end over the neighbour and past the tolerance from its
boundary, touches the neighbour there, a pinch, which the crossings' order across the line
hid, asking two diagonals between the edges instead, find fo; two faces each in the
other's plane are overlaid in the first's, at the bands of their model coordinates, so
the frame decides nothing, find fj, §6), so solids touching along a line or at a
point pass, a point of two shells' faces needing only one's boundary (a corner on a face
splits no face; a vertex loop could record it, once the mesher and the STEP writer take
one), and a face passing through or lying on another does not (`faces_intersect`,
named before any pinch the pairs find, the pairs and a place's pieces taking no order a
mirror keeps, find fo; a point at a face's boundary to rounding read on it and off it,
on the side the face's loops put it, every such point of the pair alike, and refused
`at_tolerance` only where two of the readings differ, or one is refused where the first is
not (up to four, with the angle's: `overlap.agreed`, `planar_faces.Band`): a box's
edge crossing a union's side the tolerance to rounding from the side's bottom edge,
outside the side by its loops and on its own face's boundary, touches there or is no
piece, and was refused one way round and made the other, the bottom edge joined on either
operand's line as near the faces, `simplify.hold`'s least record, find ge, 2026-11-29);
and each shell lies where the other shells' winding numbers sum to 0 for an outer shell
and 1 for a void, at a point inside one of its faces clear of every other shell (`overlap.onShell`: on a face of another the other winds a half, on an edge of it twice a half, a whole number that counts nothing; two solids touching along a line through a face's centroid were said to overlap, find dk, 2026-11-22) (`shell_overlaps`; each face's solid
angle summed over its own triangulation, spurs and slits taken out (`triangulate.splitSlits`: a step the loop runs both ways bounds nothing, a bridge from the outer loop to a hole as much as a spur; a bridge was handed to the triangulator whole and refused, find cp, 2026-11-22), never a fan from one corner,
whose triangles overlap outside a face that is not convex and cancel there only by the
signs of their rounding: a sample in the plane of another shell's notched face wound 1,
the 10K fuzz session, 2026-11-14): voids inside an
outer shell and not inside each other, shells apart, any nesting right; run on every
boolean result in the tests and on the fuzzer's extruded solids; curved face pairs M5);
hole loops inside their outer loop and not inside each other (a planar loop of lines and
arcs by the exact ray parity, `math/ray_crossing.zig`; any other by the polygon of four
samples a coedge, which answered for all once: a half circle is half an octagon, and a
round hole 0.3 inside a disc's rim between two samples was outside its outer loop,
`hole_outside_outer`; the audit of 2026-11-22); the point at infinity is
outside every outer shell; void shells inside the outer shell and not inside each other; singular vertices of a solid (its faces about a
vertex not one fan, a solid touching itself at a point) as warnings; and the pcurves' lift at
their ends too. OpenGeometry's two pcurve rules
(research/opengeometry.md §6, 2026-11-11): every coedge's pcurve, at nine parameters from
the edge's start to its end, lifts onto the edge's curve within `approx` (level 2; level 1
asks it at seven between the ends) and, at level 1, lies in its face's UV box within the zone over the surface's metric there (`pcurve_outside_box`), and consecutive coedges of a loop join
in UV within that slack (`pcurves_disjoint`); a period apart is no joint, for every maker's loops
close in UV and a piece of a seam drawn at the other end of the turn measured a cylinder at half
its volume (2027-01-01). A degenerate edge has a pcurve (`pcurve_missing`), for the
projection of a point says nothing of the places it runs through: passed by, a sphere's pole with none
was sound and its mass refused (2027-01-02); any other edge's place is its curve's projection. Where
the turn such an edge runs on cannot be told the face is `limit_exceeded` (its shell's error is infinite, so
no way round is read off the other faces), and one whose measured area is negative is wound
backwards (`integrals.runsBackwards`). Where the
face is a point, from side to side of its box within the zone (a pole, an apex: the metric
vanishes), the slack is the zone over the metric where the face is widest (`check.slackAt`): every parameter is one place in space there, so the lift
says nothing of a degenerate edge's pcurve, but the face is measured and meshed by it. With
no limit there a sphere's pole moved a turn along measured half its volume, and a sphere
without its degenerate edges nothing, both valid (find nq, 2026-12-27). Not the parametric
tolerance, taken as radians: 1e-5 on a radius of 1000 is 1000 zones. The first
run of these rules over the primitives and a revolved stadium found `revolve` giving a
torus face a `v` range below the domain, and its two spans of one arc disagreeing on the
direction of `v` (the tangent of a turned copy against the profile's frame): the profile's
arcs are now split at the torus's seam first (D7) and the direction read from the
generator at angle 0.

From level 1 the report grades every shell in one vocabulary with the mesh validator
(`topology/condition.zig`, research/truck.md §2, 2026-11-11): `irregular` (an edge on more
than two faces, or none) < `regular` < `oriented` (the two uses of every shared edge run
opposite) < `closed` (every edge on exactly two faces), and beside it the singular
vertices, found over the whole body (two shells sharing a vertex record share it, which
neither alone can see) by grouping the coedges leaving each vertex into fans (a coedge and
the partner of the coedge before it, or that coedge itself when it is a degenerate pole or
apex edge) and charged to every shell using the vertex. `mesh/validate.zig` grades an
output mesh the same way by its indices (edge uses and directions, each vertex's link of
opposite sides one chain or not) and counts degenerate triangles; `CHECK_EDGE_PAIRS` is
`closed` with no singular vertex and nothing degenerate. (A lens thinner than its chords,
pruned from a ring as a spike, refines the face's arcs like a crossing does, since on a
solid its two sides would collapse onto one quad; `FaceRange.spikes_pruned` marks a face
still pruned past the doubling limit, and a warning names it (`limit_exceeded`; silent
until the mesher audit of 2026-11-22). A spike is where the ring turns back on itself: its
neighbours one mesh vertex, or two along one ray from it to rounding, D27's band at the
ring's coordinates, `tessellate.foldAt`: two arcs from one vertex to points of one line
through it, each one chord, fell onto the line, and the region between them had a polygon
of three points of one line and one triangle of no area, find cf, 2026-11-22. A tip with two
different neighbours stays in the mesh as a triangle of no area, so the sides beside it keep
their edges and the mesh is closed. Its face is refined unless no finer mesh opens the fold:
its two steps the finest there are (`edges.isFinest`), or its near one within the zone, as
beside a cusp where the arcs part by less than rounding (find nn, 2026-12-30). The fold is
the owner of that reading and reads it at the band the triangulator reads a point touching
an edge by (`triangulate.crossingPair`), since a fold is a touch at this resolution and,
as the triangulator's refusal of a touch, sends the face back to be refined: a reading
within the band, never a choice that refuses nothing. The audit of 2026-12-14 (O3-c,
2b302be1) gave it the largest band (1.4e-7), and two arcs crossing at 7e-3 rad, the one's
grid point 1.3e-5 from the tip at every doubling (its distance off the other's chord the
short chord times the angle, which no doubling shrinks), read as a fold: the tip pruned
from both caps of the extrusion while the sides ran through it, the mesh open (find kl,
2026-12-16; a wedge within the band at its own placement, past about 2e6 from the origin, was
still pruned from the caps alone until such a tip stayed as a triangle). Before a ring is pruned, its loop's spurs and slits, an edge it runs both ways where another solid touches the face along a line, are taken out, `triangulate.splitSlits` (a seam, its two sides apart in UV, never; a bridge from the outer loop to a hole was handed to the triangulator whole and the face failed, find cp, 2026-11-22), and a topological spur no longer counts as a spike that refines the arcs.) The edge findings name their
condition (`edge_coedge_count`: irregular; `partner_same_sense`: regular, not oriented;
`open_edge_in_closed_shell`: oriented, not closed).

**The paves' canary** (Leo, 2026-12-03). A pave misread, a merged vertex the paves read
off an edge it lies on, is no rule of a made body: a result may hold a vertex within reach
of an edge of its own face that no decision misread (§6, find fo's chain), and the checker
leaves a sliver's sense to the sliver rule (find gs), so gm's misread (a hull's corner
2.55e-5 from a union's edge's segment and 1.1e-5 from its line, read by the segment alone)
would now show as a sliver refusal alone. It is caught where it is made: at the end of
`pave.run`, in every build with runtime safety (Debug and ReleaseSafe, which the tests and
the fuzz sessions run; nothing in ReleaseFast), `Paves.misread` asks every merged vertex
against every straight edge of an operand none of whose vertices it holds (vertex–edge's
pairs) by the one predicate the paves decide by (`incidence.Decider.onEdgeOrLine` over the
segment between the edge's merged ends and its line between their feet), not through the
paves' trees: it passes over the vertices outside a box of its own about the two, grown by
twice the farthest a reading reaches (against every edge, a plate less 1,600 boxes spent half
its time here, 2026-12-30), and a pair it reads on (`same`) whose edge has no pave at
the vertex stops the process (`std.debug.panic`, naming the vertex, the edge and both
readings). The fuzz harness keeps a crash as a find with its run's replay line
(core/scripts/fuzz_run.zig). It judges the decision, not the result: a pair read apart is
no misread whatever the result does with it later, and a vertex against its own operand's
edges is the operand precondition's. A pair at the reach to rounding is the paves' to
refuse (D27), so one left standing at their end was never asked, and trips it too: an
edge's box in the trees that reached the reach and not the band past it left a corner
2e-14 past a gapped edge's reach, square to the box's side, unasked and the boolean made
(the edge matrix's gapped-edge family, 2026-12-03). On 18b2a28c's paves it trips on gm's replay (the corner 2.55e-5 and
1.12e-5 off); on the paves before 65cb6c63 on every failing case of the edge matrix's
off-end strips family, a point past the segment's end within reach of the line's end
(the off-end edges family's cause, edge–edge reading segments only, leaves no unpaved
vertex and is not its). Its first trips in the fuzz sessions were misreads of a pair never
asked: edge–face's crossing of a corner's edge, within reach of the corner's other edge by
that edge's gap, never tried against its own operand's edges (finds gt, gu and gv, 2026-12-03;
without the canary a sliver and a pinch refused later, or a result made). `pave_test.zig`
holds a hand-built misread and near misses.

One negative fixture per rule: `topology/check_test.zig`'s `MALFORMED` table builds each
defect in code and names its rule, and the same defects are a JSON corpus of malformed
bodies with their verdicts (`src/fixtures/malformed/`, M4; research/opengeometry.md §6):
each file the reader refuses (an index past its table, an unknown version or kind) or the
checker names first at its level, as its `.verdict.json` says; the files are written from
the table (`-Dupdate-snapshots`) and are the body reader's fuzz seeds too.

### 9.2 Tests every operation carries

- **Properties**: result passes `check.run` at level 2; Euler–Poincaré per shell;
  `volume(A ∪ B) = volume(A) + volume(B) − volume(A ∩ B)`; `volume(A − B) + volume(A ∩ B)
  = volume(A)`; translation and rotation invariance of all measures; `op ∘ inverse` for
  Euler operators; a transform of a body is the body with transformed geometry and
  identical topology; tessellation edge pairs and watertightness.
- **One size for a band** (`band_size_test.zig`, finds lg, li and lj, 2026-12-24): D27's
  band is the rounding at a size, and the size is a length from the origin, never a largest
  coordinate: a turn about the origin keeps a length, and changes the largest coordinate by
  up to √2 in the plane and √3 in space, so a gap past its limit by between the least and
  the most of such bands was made in one frame and refused `at_tolerance` in another. The
  length covers what the measure rounds by: a point's own (`canonical.magnitude`,
  `overlay.magnitude2`), a circle's or an ellipse's `|c| + r`, which its points are computed
  at (`check.curveReach`), and for a decision about a model its farthest vertex's or curve's
  (`check.extentOf`: the checker's edge lengths, the
  overlap rules' gate; for the paves and the operands' feature size also where a line or a
  plane it kept is computed, `check.computedAt`; a profile's distances from its axis, `ProfileFrame.scale`), a slice its solid's farthest point's or its lines' and planes' own (`Section.farthest`), the
  hull's farthest point's, or a revolve's farthest swept circle's
  (`ProfileFrame.sweptReach`, no less than its solid's, so what the turn's rule makes the
  checker does not refuse). Never a box's corners, which a turn moves; a box
  bounds a search alone (`Box3.reach`). The scale guard still holds the largest coordinate
  (§12, `canonical.largestCoordinate`), so a point it takes may lie √3 times as far, and a
  search's cells allow for that band (`canonical.widestBand`); a tie's (`tieToRounding`)
  is a fixed number and stays. The tests put one measure of each kind past its limit by
  shares of its band, 40 turns, mirrored, either way round, in place and 3e5 out, and ask
  one verdict of every frame.
- **Oracles**: analytic volumes and areas of primitives and their booleans (a cube minus
  a cylinder is `a³ − πr²h`); SolveSpace's pair of "no naked edges + analytic volume" per
  regression; OCCT's per-case triple of entity counts (vertices, edges, faces, shells),
  area and volume, and the largest gap in the result, so that tolerance creep fails a
  test before it fails a model.
- **Differential**: Locus's tessellation against Manifold through KupCAD's parity tests
  (same bounding box, volumes within the chordal error); brute-force reference for every
  accelerated routine (BVH vs. all pairs, grid weld vs. linear scan).
- **Degeneracy corpus** (`test/corpus/`): named configurations, each a test — cube in
  cube, touching faces (same and opposite normals), touching edges, touching vertices,
  coplanar overlap, equal-radius crossed cylinders, tangent cylinder–plane, coaxial
  cylinders, sphere through a pole, a boolean whose curve crosses a seam split, a cut
  exactly through a vertex, collinear overlapping sketch edges, cocircular points.
  SMLib keeps ~60 such surface-pair files; OCCT and SolveSpace fixed each of theirs after
  a bug report, so the list is seeded from their issue history.
- **Fuzz**: coverage-guided, as KupCAD's language is fuzzed (`std.testing.fuzz` with a
  `Smith` choosing the input, `zig build fuzz-run -Dfuzz-runs=<runs>` searching from a
  corpus nightly and failing on a find, which Zig 0.17's `zig build fuzz --fuzz=<runs>`
  reports but exits 0 on; a plain test run replaying the corpus; searching in ReleaseSafe,
  `-Doptimize=safe`, which keeps every check Debug makes but the testing allocator's stack
  traces at 10 to 80 times the runs, a find replaying bit for bit in Debug, 2026-11-21;
  the sessions until then ran Debug, as fuzz-run did not pass the mode on): the body JSON reader
  and later the STEP reader on any bytes; the 2D kernel on generated rings of points on a
  coarse grid with operation chains (M2); the overlay alone on generated arrangements of
  near-tangent arcs, its labels checked at a point inside each face against each input's
  own crossings, exactly (`locus_overlay`, 2026-11-12); booleans of solids (`locus_solids`,
  2026-11-13): boxes and hulls of points on a coarse grid, turned (a quarter, a half, an
  eighth, 0.3 rad), scaled per axis and moved by half-steps, one placement in sixteen by an
  extreme, in chains of booleans (all three of a pair, for the identities) and cuts by a
  plane, every result through the checker, the overlap rules and its report, the
  identities exact but for the slab of faces closer than the intersection tolerance, which
  the boolean takes for one plane; a refusal by design is clean, the general path failing
  on valid planar operands a find; with a parameter sweep beside it
  (`boolean/parameters_test.zig`: a cut's normal and offset, a boolean's tolerance, an
  operand's placement, at every extreme). Every result is valid or a clean
  error, nothing leaks, the area and volume identities of booleans hold exactly, and no
  run hangs (every traversal is bounded by entity counts). A failing run prints its every
  draw as a `replay:` line, and `zig build test -Dfuzz-replay=FILE` plays such lines back
  (the bytes Zig saves do not replay through the Smith on a plain run), so a find becomes
  a regression test. A run that panics prints nothing (Zig lets a test install no panic
  handler), so a fuzz worker also writes each run's line into the cache's
  `f/draws-<kind>.txt` as it draws, one write per draw, and clears it when the run ends;
  `zig build fuzz-run` prints a file left with a line as the run a crash interrupted
  (`-Dfuzz-draws`, which core's build sets; plain and wasm runs write nothing). The
  wall-clock bound: a watchdog thread in the worker stops a run past 120 s (forty times
  the slowest seen) with a panic, so a hang leaves its line as a crash does.
- **Edge-case matrix** (`boolean/matrix_test.zig`, Leo, 2026-11-16): the configurations
  the solids fuzzer's finds came from, drawn on purpose. Nearly every find was two
  features of two operands at a boundary of the tolerance (the reach, the minimum feature
  size, the rounding band about either) in an orientation where one decision was made in
  two places; a family places two solids by one feature pair (a face along a face, an
  edge along an edge above or beside it, a face along a thin plate or a flat
  tetrahedron's knife edges, cut on a diagonal past its thick middle, an apex over a
  face, an edge, a corner or an end's strip, a face at a hollow box's wall, a face along a
  solid whose corners carry gaps, a notch's apex at the edge of a face at an angle to it)
  and walks a ladder of distances in intersection
  tolerances, angles and the second operand's zone. Every case runs the fuzzer's own
  oracles (`boolean/oracle_test.zig`, one module for both drivers) and the step under
  rigid moves; failures are listed by family. A fast tier runs with the tests (about a
  minute in Debug); `-Dedge-matrix=true` runs every value, as the nightly does (some
  35,000 cases and 63,000 next steps, seven minutes in ReleaseSafe). Its knife family drew
  find (ag) before the fix.
  The full tier is gated both ways on its **outcome file** (`src/fixtures/edge_matrix.txt`,
  from the vcad research, 2026-12-09): a section per family, a line per case in the order
  drawn (its key, 48 bits of its name's hash, as the names would make the file 5.4 MB; how
  it ended: `m` made, `u`/`i`/`d` and the code of the first operation refused, `n` not
  built; and for a case made how each next step ended), and the run fails on any difference
  from it, a refusal turned made as much as a case made turned refused, listing the changed
  cases by name, old → new. A meant change is written by `-Dedge-matrix-bless=true` (the
  full tier, each family rewriting its section, the sections sorted by name) and
  **committed on its own**, its message listing the changed cases and why; never in the
  commit of the change it excuses, so the review sees the kernel change judged against the
  old file first. The per-family summary lines (`edge matrix, <family>: …`, `  refused
  <code>: …`) print as before.
- **Rounding oracle** (`rounding_oracle_test.zig`, the rounding audit of 2026-12-27): one table
  of the functions that own a height, a distance, a centroid or a ray's hit, each with the
  ulps of its points' size it may be off, drawn from a hundredth to a million long and down
  to a billionth as wide or as lean, points and segments turned and mirrored too, and judged
  from the stored numbers in `f128` (`test_exact.zig`, which their own tests read too). All but
  a point's distance from a segment had been wrong by many zones on long thin shapes, by a
  formula that cancels there: a new owner of such a number is a row more. 200 draws a cell with the tests, 20,000 in the nightly (`-Doracle-draws`).
- **Mutation sweep of the band and tie sites** (`core/scripts/locus-mutants.py`, M4's
  closing check, 2026-12-07; brepkit's `cargo mutants` run per diff): every D27 band use
  and tie (a `Comparison` made, a verdict read, a paves' `Decider` call, `either`/`both`,
  `sameToRounding`, `tieToRounding`, `roundingAt`, `largestBand`, a band read whole, and
  the listed branches: `TieFace`'s steps, the weld set's zone tests, the overlay's order
  about a vertex), each mutated a few ways (the band dropped, doubled, halved; at the
  tolerance read as the same, as apart, by the exact side; the other connective or one
  operand; a tie or a branch negated), judged by the integration families alone (the edge
  matrix in full, the fuzz finds' replays, the ties, band (D27's refusals at their limit
  through every move, `band_test.zig`), degeneracy, coverage, overlay and offset tests,
  ReleaseSafe), never the unit tests, which pin a site to itself. All sites
  are rewritten at once into a schema read at run time (`LOCUS_MUTANT`), one build; a
  clean run traces which mutants would change a value on a judging test's path, and only
  those run. A mutant is killed when a judging test fails or crashes; one that survives
  names a missing family case (added) or a decision that cannot change an outcome
  (reported, to simplify). Scoped: `--file boolean/pave.zig`, `--site <id>`,
  `--kind tie`, `--in-diff origin/main` (the sites a diff touches);
  `python3 core/scripts/locus-mutants.py list` shows the sites, `run --jobs N --out r.json`
  sweeps them, `report r.json` writes the table.
- **Allocation failure**: every operation under KupCAD's failing-allocator sweep leaves
  nothing allocated and its inputs untouched.
- **Determinism**: §6.
- **Known issues**: `KNOWN_ISSUES.md` with an expected-failure test per entry, removed
  with the fix (usd-brep's process); created with its first entry (Leo, 2026-11-13): a
  finding not fixed at once is written down and tested, never left waiting silently.

### 9.3 Parity with the mesh engine

KupCAD runs the same script on either engine (`CAD.config(engine: :brep)`), and the rule
is that **the script means the same on both**: the same options, the same results, the
same refusals. Locus cannot test this itself, since it knows nothing of KupCAD; the tests
live in KupCAD, in `core/src/kernel/parity_test.zig` and `invariants_test.zig`, and every
milestone extends them with the features it unlocks before its `supports` flag is flipped.

*Options.* Every parameter a method takes maps to one Locus input with the same meaning:
`segments` → `Resolution` (one implementation of the segment rule, Locus's, used by both
drivers, so both engines cut a circle into the same polygon, §7.7), `tolerance` →
`Tolerance.zone`, `center:`, positional and keyword forms, ranges. Defaults live in
KupCAD's `EngineConfig`, never in an engine. A parameter one engine cannot honour is
refused through a `Feature` flag with the "can't … yet" error, never ignored (an ignored
`segments` or `twist` is a stand-in result).

*Results.* Same bounding box. Locus's exact measures (volume, area, centroid, genus)
agree with Manifold's mesh measures within the bound that follows from `segments`, not a
loose epsilon: a circle of radius `r` cut into `n` segments has area `(n/2)·r²·sin(2π/n)`,
so a cylinder's volume deficit is known exactly and the test asserts it. Locus's own
tessellation at the same `Resolution` reproduces Manifold's mesh measures to floating
point, since the vertices are the same points. `decompose` gives the same number of parts,
`contours` the same polylines, names, materials and tags survive the same operations,
and an empty result is empty on both (`empty`: a boolean that removes everything never
raises on Manifold, so never on Locus).

*Refusals.* An argument one engine refuses, the other refuses with the same message (the
`REFUSED` table). Validation therefore lives in KupCAD's methods, before either driver.

*Properties.* The invariants suite (closed mesh, measures consistent with the mesh,
inclusion–exclusion, rigid moves keep volume, `scale(s)` multiplies it by `s³`) runs its
`SHAPES` on both engines; a property that holds on one and not the other is a bug. On the
B-Rep engine (`BREP_SHAPES`, since M3) the mesh's volume, area and box are held to Locus's
exact measures within the chords at 64 segments a turn (3ε, ε = 1 − sin θ/θ: a doubly
curved surface is a polygon revolved, its section's area, centroid and turn each ε short).

*Meshes compared* (M3, `kernel/mesh_compare.zig`, research/solidcraft.md §1): two closed
meshes without booleans, by the sampled symmetric distance (each surface sampled at its
corners and at most `spacing` apart, each sample's distance to the other surface through a
triangle tree) and the volume inside exactly one (lines along z over both, each triangle a
step in or out by its normal's side, the edge test computed from the edge's lesser end so
the two triangles of an edge get opposite values). The case rig compares the two engines'
meshes of every corpus case both build, both at 64 segments a turn: within the diagonal
times `1 − cos(π/64)` of each other, what only one holds within a shell of that thickness
over the surface.

*Allowed differences.* Exactness itself (Locus's circle is a circle, Manifold's the
polygon; the bound above is that difference) and what `supports` says is missing; and,
each a decision of Leo's and in the parity tables, what Locus refuses by design where the
mesh engine builds (a pinch one solid cannot hold: a shell touching itself, or a void
touching its outer shell or another void, at a point or along a line, M4's degeneracy
corpus and research/manifold-parity.md, where the mesh engine keeps the contact as
coincident vertices of separate components; operands the intersection tolerance apart to
rounding, D27). Where the mesh engine approximates by design (offset by shrink-then-grow,
curved hull as a polyhedron), the approximation is documented and the exact result is
allowed to differ by the documented amount. A third kind of difference is a bug on one
side; Locus is presumed right only once its oracle tests (§9.2) pass on the case.

*How the tests grow.* The `SHAPES` and `REFUSED` tables are the registry: M1 adds sphere,
cone, extrude, revolve and the measures; M2 the sketch operations and contours; M3 ray
casts, `contains_point`, `min_gap` and face queries with the same answers; M4–M5 the
booleans and the degeneracy corpus run on both engines; M6–M7 lofts, sweeps, offsets,
fillets. `kupcad dev brep-readiness` (§12) runs every example on the B-Rep engine and lists
what each still lacks; every example it builds is held, in `examples_test.zig`, to the mesh
engine's parts, boxes and mesh volumes (the B-Rep engine's own mesh, cut on the same grid,
encloses the mesh engine's volume to its floats), so parity holds over the corpus and not
only the tables (M4: the phone stand, the planetary gearbox and the text). The parity test
reads Locus's box from the kernel (M1's `bounding_box`), and holds a STEP export's box,
for the shapes its vertices and circles reach, to it at `1e-9` (M0's full-precision
writer).

*The case rig.* Beside the tables, `tools/dev/cases.zig` is a rig of cases with their own
right answers (research: SolidCraft's kernel-cases): each a script, what it is, its
answer with the **formula in words** (`method`), where it came from (`from`: a plan item,
a fuzzer find, a report) and whether the answer is a closed form (`analytic`) or an
identity (`invariants`); the answer is never a kernel's output. Cases are ordered as a
**ladder** by tier (primitives, booleans, profiles, sweeps, holes, fillets, offsets,
patterns, cumulative parts), each tier on the shapes of the tiers before it. `case_rig.zig`
runs each case on an engine within a time limit and judges it: `pass`, `fail` (off its
answer, refused where a result was due, or built where a refusal was due, which says the
milestone landed and the case wants its closed form), `crash` (the host failed under it),
`hang` (past the limit), `refused` (by design, until the milestone the case names, counted
apart). A tier's **frontier** is its first case that fails, crashes or hangs; a case known
to fail is listed in `KNOWN_FRONTIER` with why, and the test holds the ladder to exactly
that list, so a regression and a fix that forgets the list both fail. On the B-Rep engine
the volume must match to 1e-9; on the mesh engine within the case's chordal bound. The
ladder with its frontier closes the `brep-readiness` report (§12). The first run found
the sweep case's own answer wrong (the profile's x rides the radius inward), the B-Rep
engine refusing to sweep an empty sketch where the mesh engine sweeps it to the empty
solid (fixed), and `cube(round_r:)` chorded on the exact engine (the known frontier).

---

## 10. Roadmap

Each milestone ends with its tests green, `check.run` level 2 on every fixture, the
parity and invariants tables extended with the scripts of the features it unlocks and
green on both engines (§9.3), the KupCAD `supports` flags flipped and the corresponding
`brepLacks` tests retargeted, and the docs updated. Line counts are estimates of the delta including tests.

| # | Milestone | Scope | Unlocks in KupCAD | ~lines |
|---|---|---|---|---|
| M0 | Foundations | Package (`build.zig`, zon, standalone tests); pure Zig (LM, Jacobi, exact predicates ported; `Parallel` interface); the §5 model (edge records with intervals, coedge partners, intrusive loop lists, flags, tags, `Tolerance`); geometry kinds incl. ellipse, extrusion, revolution, with the full parametric contract; NURBS core algorithms; hashed-grid interning; transforms over all kinds (uniform scale and rigid moves exact, non-uniform scale turns analytic faces into NURBS or is refused, mirror flips `same_sense`); checker v1; body JSON; `Diagnostics`, `Options`, `Limits`, cancel (§4.1); `body.hash()`, trace mode, bench skeleton (§12); rewritten README | `transform` | 7k |
| M1 | Exact primitives and sweeps | Sphere, cone, torus exact (D7 split, degenerate edges); extrude and revolve of sketches of lines and arcs; bbox, volume, area, genus; STEP for every kind | `sphere`, `cone`, `extrude`, `revolve`, `volume`, `surface_area`, `genus`, `bounding_box` | 5k |
| M2 | 2D kernel | Overlay engine; sketch booleans, offset, hull, contours, measures; planar tessellation (monotone + Lawson) | `sketch_boolean`, `offset` (sketch), `sketch_hull`, `sketch_measure`, `sketch_contours`, `polygon` | 5k |
| M3 | Meshing and queries | Edges-first tessellation of curved faces with per-face ranges; point-in-body; ray cast; min gap; face queries; plane section (`slice`) via imprint; per-face material attribute | `mesh`, `contains_point`, `ray_cast`, `min_gap`, `faces`, `slice`, `materials` | 5k |
| M4 | Booleans on planar bodies | The full §7.4 pipeline with planes only; BVH; containment table; batch chains; `trim_by_plane`, `decompose`, `empty`; fuzz harness; degeneracy corpus (planar part) | `boolean` (planar), `trim_by_plane`, `decompose`, `empty` | 6k |
| M5 | Booleans on analytic bodies | Exact pair tables; coincidence and tangency detection; marching with Newton for the rest; approximate curves and pcurves with recorded gaps; simplify for curved faces; curved hull as a polyhedron at `Resolution`, documented approximate | `boolean` (all), `curved_solid_hull` | 5k |
| M6 | NURBS surfaces | Loft (skinning), sweep along a path, twisted and tapered extrude; general surface–surface marching; projection (silhouettes) | `loft`, `extrude_twist`, `extrude_scale`, `project` | 5k |
| M7 | Local operations | Exact analytic offsets, shell, convex Minkowski; fillet phase 1 (single edge, constant radius) and chamfer on the four-axis option structure; then phase 2 (tangent chains) and phase 3 (corners) | `offset` (solid), `minkowski`, fillets | 6k |
| M8 | Interop and API | C API with opaque handles and error codes; binary body format; parallel tessellation and intersection (browser workers as a `Parallel`); STEP reader (AP203/214 B-Rep subset, with the input normalizer) last, once M4–M7 are stable | — | 4k |

Order rationale: M0 is the only milestone with no new capability and must come first
because every later one would otherwise be rewritten; M1–M3 give KupCAD exact single
parts with pictures, measures and STEP, which is already a usable B-Rep mode; M4 before M5
because every boolean difficulty exists on planes and is debugged there without surface
intersection noise; M6–M8 are independent of each other.

"Never" within this plan: non-manifold topology, a healer, exact rational arithmetic,
randomized incremental Delaunay as the tessellator, BSP booleans, F-rep evaluation,
assemblies, features.

**Extension points.** The plan leaves room, in these places and no others, for what is
not scheduled: a new curve or surface kind (one array, one `switch` arm per contract
function, §3); a new `Parallel` implementation (browser workers, a thread pool, §4);
the fillet option axes (§7.8); N-ary booleans by General Fuse cells (D17);
a STEP reader behind the same body JSON and
normalizer (§7.9); a C API over the Zig one (M8); per-face attributes beyond a `u32`
through the tag table (§8). Anything else new is a plan change first (§11).

---

## 11. Decisions

| # | Decision | Instead of | Why |
|---|---|---|---|
| D1 | Explicit `Edge` records with `[t0, t1]`; coedges reference them | Curve id on each half-edge, full circles | An edge's geometry stored once; parameter intervals make edge identity unambiguous (H p.203); OCCT, SMLib, Stroud all have it |
| D2 | Intrusive index lists for face→loops, shell→faces, body→shells | `(start, len)` ranges | O(1) insertion anywhere; the range form corrupted `kemr` |
| D3 | A `Body` owns its arenas; operations return new bodies | Many solids in shared arenas | Value semantics make "inputs untouched on failure" and the DAG cache trivial; it is how the driver already uses Locus |
| D4 | Pure Zig; `Parallel` injected | Eigen + oneTBB C++ bridges | Standalone build, Wasm without flags, one toolchain; the numeric routines are small |
| D5 | One `Tolerance` per body (zone / xsect / approx / angle), gaps recorded per entity, never grown | Per-entity tolerances, global constants | SMLib's scheme with its stale-tolerance lesson; KupCAD's parity rule that one `tolerance` means the same on both kernels |
| D6 | Exact predicates for 2D combinatorics, thick tolerances for 3D classification | One epsilon everywhere | Consistent sweeps and flips; tolerances where exactness is impossible (RTCD ch. 11) |
| D7 | Faces are never periodic: split at seams; a seam and its vertices decide nothing (Leo, 2026-12-10): no feature of the length rule, the nearest features or the vertices kept apart, an arc across a seam vertex measured as one run between real vertices (`topology/smooth.zig`, §7.3), the seam where D7 puts it | One face with a seam edge; a seam vertex taken for a feature, which put an edge the tip's height long next to it wherever the frame put the seam by a vertex (a disc and a triangle united, extruded or revolved: refused in place, made mirrored) | Removes a class of defects every seam-based kernel still has; SolveSpace's experience |
| D8 | Analytic surfaces plus extrusion and revolution kinds; NURBS only where needed | Everything as NURBS | Exact primitives, exact extrude/revolve, trivial STEP, cheap intersections for most of KupCAD's models |
| D9 | Map overlay in UV as the one face-splitting engine, its weld at the zone included (kept by Leo, 2026-11-14) | 3D segment slicing per face; a walk of the paves' pieces with no second weld (OCCT's WireSplitter, tried 2026-11-14) | Exact combinatorics; shared between 2D and 3D; the deleted attempt's slicer is what hung. The walk failed where sections stray up to the tolerance outside their face and where pieces nearer than the zone would leave fragments that thin: the weld is what makes the paves' decisions an exact planar map (§7.4) |
| D10 | Stroud's stepwise boolean, Hoffmann's once-only incidence, no post-repair | Split then heal | §2 |
| D11 | Approximate curves and pcurves allowed, flagged, within `approx` | Exact or nothing | Plane∩torus and cylinder∩cylinder have no closed form; every kernel approximates here |
| D12 | Degenerate edges for poles and apices | Vertex loops, pole-free spheres | Standard in OCCT/SMLib/STEP; keeps every face a UV box |
| D13 | Edges-first tessellation, monotone partition then Lawson flips | Bowyer–Watson with boundary recovery | Watertight by construction; deterministic; CDT in a dozen lines |
| D14 | Tags and a change log for naming | Stable indices | Indices renumber on compaction; tags copy on split and union on merge |
| D15 | A checker that returns findings, run after every operation in tests | Boolean `isValid`, repair | The test oracle must say what and where |
| D16 | Interferences resolved in dimension order (V–V … E–F) before face–face curves | Face–face first, then repair | Coincidences are found where they are cheap and exact; OCCT's order, 20 years of fixes behind it |
| D17 | Two-body Mäntylä selection first; General Fuse cell algebra later for N-ary batches; the general imprint–classify–assemble path first, fast paths only as optimisations in front of it, refusals from its own analysis | General Fuse from the start; handlers per operand family | The two-body pipeline is debuggable on planes in M4; cells generalise it without changing phases 0–3; OpenGeometry's family handlers grew a 25k-line general path that refuses in seconds (research/opengeometry.md §4; restated 2026-11-12, §7.4) |
| D18 | A mirror leaves a surface's frame left-handed; normals carry the frame's sign | Reparameterizing mirrored faces (`u → −u`, loops and pcurves remapped) | Every parameter, pcurve and edge range stays as it was; STEP and OCCT allow indirect placements (2026-11-06) |
| D19 | NURBS knots stored as the full vector; multiplicities derived on export | Distinct knots plus multiplicities | The book's algorithms index the full vector; repeated knots are exact copies made by insertion (2026-11-06) |
| D20 | A non-uniform scale keeps planes, lines and NURBS; the other curved kinds are `NotRepresentable` and the driver refuses them as a feature | Converting them to NURBS | A circle's NURBS form has another parameterization: the stored pcurves would not fit it (2026-11-06) |
| D21 | `Checkpoint` is a copy of the body | A snapshot of the tables' lengths | Operators relink existing entities, which a length snapshot cannot undo (2026-11-06) |
| D22 | The trace is a sink the host supplies (`Trace{context, write}`), fed body JSON per phase by `io/trace.zig`; an operation may import `io` for it | A directory path Locus writes into | Locus touches no file system (§4's targets); the host (`kupcad dev brep-trace`) names and writes the files (2026-11-06) |
| D23 | KupCAD's driver keeps the first finding of a failed operation on the thread, and the script's error carries it (`polygon failed: an edge is shorter than …`) | The kernel interface's null alone | The driver interface answers a failure with null and the findings would be lost; the reason is what a readiness report is for (2026-11-06) |
| D24 | A hull of a sketch with arcs is refused by the driver (`curved_hull`, as a curved solid's hull is) until the hull keeps arcs; Locus's `sketch/hull.zig` keeps them since 2026-12-11 (the exact hull of vertices and arcs, §7.5; Leo: frame-independent, it hulled the vertices and the arcs' extreme points along the axes, which a turn moved), and KupCAD takes it the same day (Leo: the hull of a sketch is the convex hull on both engines, the mesh engine's of its circles' segments, the precision difference of every curved operation); a curved solid's hull stays refused (`curved_solid_hull`, M5) | Answering the polygon through the extreme points | A disc's hull of area 2r² is a stand-in for πr², the kind of answer the parity rules forbid; the arc hull (tangent lines between arcs) is a later item (2026-11-06), done 2026-12-11 |
| D25 | A sketch offset is the sheet plus or minus the band its boundary sweeps (sweeps and joins as simple regions, one overlay input, positive winding) | The displaced outline filled by its winding (Chen–McMains) | A feature thinner than the offset turns its displaced outline inside out with positive winding: a sliver shrunk past its width kept a region of area 0.94, and each further offset of that garbage grew it fivefold until the overlay's nesting never ended (the fuzzer, 2026-11-08); the band is the definition of the offset itself (points within the distance of the boundary) and needs no rule about self-intersections |
| D26 | In the 2D overlay the circle is the primary object and an arc piece is the interval between two cut points ordered around it by exact predicates (quadrant signs, then `orient2d` about the centre); the welded ends are the vertices; the remaining radical comparisons (discriminant, crossing in segment, which crossing a ray meets first) are exact by squaring and expansions; two circles, or a line and a circle, missing each other by no more than the zone touch, coincidence first (one vertex midway between their nearest points; within rounding of the zone refused, `at_tolerance`; Leo, 2026-11-16: the exact sign alone left two circles on the grid touching inside, radii √11.25 and √0.3125, nested by 1e-16 and a sheet's face touching itself) | Arcs as `{c, r, ccw}` beside welded ends with `atan2` span tests (today); ends plus bulge | An arc's ends are off its circle by rounding; angles are transcendental and decided topology in `lineArc`/`arcArc`; bounded-depth radicals over `f64` need no big numbers (research/li-chen-egc.md §2; Leo, 2026-11-09) |
| D28 | The boolean's result takes its geometry by provenance (OCCT's images and same-domain faces): a fragment's plane is its face's own record, copied, or for a face the paves found in one plane with faces of the other operand (`Paves.coplanar`, joined into groups, each with every face carried on a record of its faces, either operand's: a same domain, as OCCT's same-domain faces share one surface; a record is one plane to its operand and the result keeps it one, so the group's plane replaces it for every face it carries, not for the paired faces alone, which are those the other operand touches: a cap of two triangles on one record, a box flush beside it touching one, took the box's plane for that triangle B ∪ A and kept its own for the other, the cap two faces, and one face A ∪ B, `Provenance.samePlanes`, the faceted n-gon probe, 2026-12-09, decided there alone, since `simplify` merges faces of one record only, find br; one candidate per record and way its faces face, its lowest face, the rest of them alike but for their indices) of the group's faces' planes that hold every face of the group within the intersection tolerance (its corners, the merged vertices on it and its pieces' lines, 2026-11-14) and each point's gap, the reach the paves found the faces in one plane by (a corner's and a merged vertex's own, a piece's line its ends' larger; Leo, 2026-11-28, audit B's B22) and take no face they move within the tolerance of a feature it was apart from, of either operand, which the paves put on no face of the group (a wall's side moved onto its cavity's, 2026-11-15; by its own operand's features alone, a box's side given a plate's end's plane, one plane to 1.6e-13 and tied by the operands' order alone, came 7.1e-14 within the tolerance of another plate's end the paves had found 8.5e-14 beyond it, refused at the result's feature size one way round and made the other: find fu, 2026-11-29), a plane holding the group to rounding refused `at_tolerance` where, holding it, it would be chosen in place of the plane chosen by what it moves or the tie rule's geometry and the result keeps some of the group (not by the operands' order alone, nor for a group nothing of which is kept; dropped, a box's side held a corner the tolerance less 5.7e-14 off in place and was chosen, and 2.2e3 out the wall's was taken, a vertex fewer: find fn, 2026-11-29; two cases of the edge matrix's gapped solid family, a box's bottom 0.9 tolerances into a top whose corners carry gaps at two zones, turned 4e-5, now refused so, and still since O3-d), the one moving the group's kept fragments least (the volume between each and the plane, by its area centroid's height, a region of both operands by both its copies, since the result keeps the first operand's and by it alone the region moved nothing on the first operand's plane: find ca, 2026-11-21; a tie, to the rounding at the largest coordinate the tolerance takes (`canonical.largestBand`, so alike wherever the model lies: to the placement's rounding, two planes moving two plates' tops 6e-11 apart were told apart in place and tied 3.7e5 out, and a cutter's bottom at the angular band's edge moved its edge with the top 7e-3, find fl, 2026-11-29), by the boolean's one tie rule, `planar_faces.TieFace.beforeAlong`: of faces facing alike the inner plane at the group's points' centroid (the planes as far from it, and one plane, to the rounding at the largest coordinate too, `canonical.tieToRounding`, `planar_faces.onePlane`: to the placement's, two tops 3e-9 apart took the inner in place and the first operand's 3e5 out, the audit of 2026-12-06, C5) (in a group, along the way every candidate plane has a face facing, `TieFace.wayOf`, none where no one way is every plane's: read pair by pair, a group with faces facing both ways ordered in a circle, finds gc and gd, 2026-11-29), then the finer zone's, then the first operand's, the order nothing but the operands' order changes, and that only for an exact tie of the two at one zone, as OCCT's same-domain faces take the first argument's (planes it tells apart only so that are not exactly one plane: the plane between them, the third exception below; one plane to rounding but not exactly too, `Provenance.middleOf`, Leo 2026-12-16, find kh, so the first operand's plane remains only where the planes are exactly one); the planes' normals made canonical, their first non-zero component positive, turned with the solids, two boxes' tops 5e-6 apart taking the lower in place and the upper turned 0.3, the audit of the ties, 2026-11-22; Leo, 2026-11-16: the first operand's made A ∪ B and B ∪ A differ, the nightly's find (ah), and the nearest-point rule tied there and turned with the operands), a group no plane of which does refused `below_feature_size`, naming the face whose plane is nearest to holding it, its farthest point and that point's reach (four cases of the gapped solid family at one zone, the bottom 1.1 and 1.25 tolerances into the top, turned 4e-5, reach it once the paves hold the gapped edge's line by its ends' gaps, the audit of 2026-12-14's O3-d; it reported `gap_too_large` with nothing measured before); an edge's line is the operand edge it is a piece of (for a common block, the edge of the operand with more of the result's faces of its own along the piece, a fragment coincident with one of the other operand counting for neither; as many of each, the operand whose planes the kept faces along it could all take, a plane the tie rule tells apart from another of its group only by the operands' order counting as either (find ev, 2026-11-28: two tops one plane to rounding took the first operand's, and the block took the box's front line one way round, the faces all on the first operand's planes, and the wall's the other, the planes of both: a corner the zone across between the wall's side and a hull's edge a sliver on the box's line only, refused one way round and made the other), when they all could take one operand's (the line those planes meet in: a slab's top and side each one plane with a box's, both faces took the box's planes either way round and the edge between them the slab's line one way round, 1e-5 off them, the intersection's area 1.5e-5 different by the order, find cq, 2026-11-22), else at one zone the operand whose line lies nearer the planes they may take (the greatest height at the block's ends; a line in every one of them to rounding is nearest), read from the planes, not the records (two sides one plane exactly tie to the first operand's record, and by records the faces took both operands' planes one way round, the box's line 1e-4 off the top's plane, and the hull's the other: the edge matrix's family of find by at one zone, 2026-11-22; with neither line in every plane the first operand's, a hull's edge and a box's 2e-5 apart less a band, the end face of the sliver the box cut from the hull a sliver on the hull's line only, refused one way round and made the other: find fp, 2026-11-29, as `sharedLines` and `simplify.hold` choose), at two zones the finer zone's, as near to rounding at one zone (`canonical.tieToRounding`, as a piece several edges hold, `sharedLine`: to this placement's rounding, lines 1e-10 apart in height took one operand's line in place and the line between 3e5 out, the audit of 2026-12-06, B1) the line between the two (through the middles of their points at the block's two ends) where the two lines are not one to rounding (the third exception below), the first operand's where they are; the first operand's for every block made an intersection one way round and refused it the other, a corner of a face 4e-5 across a sliver on one hull's line and not on the other's, 1.67e-5 away: find bs, 2026-11-21), else its section segment's line (`Paves.section_lines`, one per segment, through its two merged vertices; collinear segments joined again in `simplify`); a merged vertex is its own point; each edge's gap covers its line's height over its faces' planes past the intersection tolerance and its ends' gaps cover its own (OCCT's `CorrectCurveOnSurface` and `UpdateVertex`; `pipeline.coverFaces`, Leo, 2026-11-18: a section line drawn through a merged vertex off a plane within its gap left an edge of no gap off its face, find au), with the height's rounding (D27's band, as OCCT's `BRepLib_ValidateEdge` sets a measured distance with a margin: the checker measures the distance another way, projecting onto the face, and found an edge whose gap was its height as the plane gave it 5.5e-16 off its face, find bx, 2026-11-21), past the zone refused `gap_too_large`. The report's `shift` bounds the volume the faces moved onto their planes. `simplify` joins edges of two lines the same within the tolerance (Leo, 2026-11-14), a chain of them at once on one of its edges' lines (2026-11-16), that line known off the span its record carries only to its rounding times the lever (`simplify.Known`; a line drawn through two points found is known between them, a section's or the line through a run's ends, find gg, 2026-11-29; a line given, a model's edge copied or moved, everywhere: a box's edge taken as known along the 2e-3 piece of it the run held was at the tolerance 3e5 out and clear in place, the run's line another there, find gl, 2026-12-02; a record holding the run only to rounding that may lie nearest the faces, its height known to that rounding, leaves the run at the tolerance, not the nearest of the rest taken: a short-span line held a run in place and was at the tolerance 3.7e5 out, the run took another line there, and the next step met the run's edge from one line and passed it from the other, find hl, 2026-12-05), and where two of its edges' lines hold the run as near the faces to rounding (lines symmetric about the faces' planes, a tie no measure of theirs breaks: by the least record the joined edge took the union's line in place and the box's mirrored, records numbered along loops a mirror reverses, and a union was refused one way and made the other, find gk, 2026-11-29) on the line through the run's two ends, through their middle (OCCT's `ShapeUpgrade_UnifySameDomain` `MergeSubSeq`), the first exception to the lines' provenance and at that tie alone (Leo, 2026-11-29; as a piece several edges of one operand hold as near its faces takes, `Provenance.sharedLine`, find hz, 2026-12-06), the tie and two records' being one line both to the rounding at the largest coordinate the tolerance takes (`canonical.largestBand`, as the planes' tie; to this placement's rounding two records were two lines in place and one 3.7e5 out, the run on the line through its ends and on one record: find hx, 2026-12-06), refused `at_tolerance` where that line does not hold the run as an edge's line must; a short edge whose two ends lie as far from the lines moved to them to rounding (`canonical.tieToRounding`, alike wherever the model lies: to this placement's rounding reaches 1e-12 apart kept an end in place and the middle 3e5 out, the audit of 2026-12-06, C3) collapses into the middle of the two, a new point (`simplify.settle`, OCCT's `BOPTools_AlgoTools::MakeVertex`; the second exception, where its start kept went by the edge's direction, which a mirror and the operands' order turn, audit A's site 33, Leo 2026-12-02), and short edges joined at their vertices collapse as one cluster, into the member nearest the lines moved to it, several as near to rounding into their centroid, each coordinate's sum correctly rounded (two short edges from one vertex collapsed one after the other, the first's middle then taken by the second, the order of the edges, which a mirror turns, put the union's vertex 1.4e-5 apart: find ii, Leo 2026-12-09), refused `at_tolerance` where that point does not hold every line moved to it; a coplanar group whose planes the tie rule tells apart only by the operands' order, not exactly one plane (one to rounding too, find kh), takes the plane between them, a new plane, and a tied common block along it the line between its two edges' lines, through the middles of their points at the block's ends, their direction, not the chord between the ends (`Provenance.middleOf`, `tiedLines`, `betweenLine`; the third exception, where two boxes touching along a line, their sides there one group facing apart 5e-6 to 1.5e-5 apart, took the first box's plane and line A ∪ B and the second's B ∪ A, Leo 2026-12-02; the line through the block's ends, a corner of each where the boxes were staggered along the line 4e-5, lay 0.24 rad out of the middle plane, and the union's edge had four coedges, find go, 2026-12-03), refused `at_tolerance` where the plane does not hold the group's points or keep its faces apart as a group's plane must; in the plane, a sketch's boundary whose pieces merge into as few edges two ways (or more) as near their lines to the rounding at the largest coordinate the tolerance takes (`canonical.tieToRounding`, a choice, so alike wherever the sketch lies: to this placement's rounding a square cap's two ways, their strays 6.5e-11 apart, were two ways in place and a tie 2.2e3 out, find ik, 2026-12-09), a choice no measure makes (a bevel or cap at the zone, a tent's ridge: mirror images), takes for each vertex the ways keep differently the middle of the first and last it can be (`chain_runs.spansOf`, `sketch/boolean.mergePieces`), a new point (the fourth exception, as site 33's middle: refused, a bevel at the zone was no sheet, finds fi and ig's tests; by the cycle's start it followed the start, Leo 2026-12-07), refused `at_tolerance` where the middle lies past the zone of the pieces it stands for or the pieces either side do not hold the vertices they pass, or, where no vertex is kept by every best way, where no pairing of the ways' vertices is shorter than another (`runs.Rounds`, find se; an exactly regular fine polygon, its own turn by a step); it merges two faces only of one record (two planes the same within the tolerance were merged too, 2026-11-14, a second decision of what the paves decide: find br, 2026-11-20) | Interning the result's geometry (the interner re-decided sameness within the zone where the paves had decided within the intersection tolerance, and patches followed: keys from the model's first point, planes held over their faces, the largest fragment's plane first); choosing the largest face's plane (it made the kernel fit a fuzz check's assumption, not a principle; the least moved volume, chosen 2026-11-16, is the measure of what the choice changes, and takes the largest face only where the planes lie alike far from the faces) | The finds of 2026-11-13/14 lived in the gap between the two decisions: pieces of one line split far out, planes 1e-5 apart one record moved and two in place, near-coplanar hull faces merged, a plate's face moved onto a peg's; and a mixed-zone union 0.0095 too large, 0.002 with provenance. The paves' decisions are guarded (D27); a second, geometric decision of the same thing is a second chance to disagree |
| D27 | A distance the paves compare with the intersection tolerance (vertex–vertex, vertex–edge, edge–edge, vertex–face, edge–face, a face in another's plane) that lies within rounding of it (64 ulps of the operands' size, `check.computedAt`: how far they reach, and where the lines and planes a cut keeps are computed, find pb; of their largest coordinate until find lg, 2026-12-24) is refused, `Degenerate`, `at_tolerance`, the stage and entity named (Leo, 2026-11-13) | Deciding it either way; classifying a fragment by its neighbours; keeping exact-tolerance moves out of the fuzzer | One configuration at the tolerance to rounding is measured several ways (a plane's gap, each vertex's height, two points' distance), and the ways disagreed: faces apart while their vertices lay on, a sliver no sample could classify, an open shell (the nightly solids fuzzer, run 43417538617). Refusing names the configuration as a merged vertex past the zone is named; a hair either side is decided. Extended to the interner the same day (`spatial/intern.zig`, `canonical.verdict`): a point, curve or surface the zone from a kept record to within rounding (64 ulps of the coordinates or lengths compared) is refused, `at_tolerance`, since two planes 1e-5 apart were one record moved and two in place (the solids fuzzer's chain moved whole). Extended to reading a body (Leo, 2026-11-26): a decision the overlap rules rest on at the tolerance to rounding (a vertex on another face's plane, where its foot is in that face or on its boundary, `planar_faces.onPlaneOf`; a point on a face's boundary, `planar_faces.place`) is refused too, `at_tolerance`, never taken as within: a union's two boxes the tolerance apart to rounding moved to 3e5 read as lying on each other, `faces_intersect` (the solids oracle's moved results, finds dt and dy). A probe, a point the caller chose and no feature of the solids (a fragment's sample, its triangulation's, which a mirror changes), at the band says nothing and the next sample decides (`planar_faces.placed`: `classify.sameDomain`, find ec; `pipeline.lyingOn`, find eo, 2026-11-27; the overlap rules' count of a shell at a triangle's centroid, `onShell` with `planar_faces.planeVerdict`, a union made in place and refused mirrored, an intersection made one way round and refused the other: the edge matrix run mirrored and swapped, the audit of order and frame, 2026-11-27). The boolean's own run of the rules on its result refuses alike; only a warning, which decides nothing, takes the plain comparison (`incidence.holds`). The band refuses; a choice that refuses nothing (a tie between two lines, planes, ends or copies, a sign, whether a measure is zero) takes its tie to the rounding at the largest coordinate the tolerance takes, `canonical.tieToRounding` on `largestBand`, never this placement's band (`sameToRounding`, `Comparison`), which grows with the model's distance from the origin, so the choice is alike wherever the model lies: two measures 1e-12 apart were told apart in place and tied 3e5 out (finds fl and hx; the audit of 2026-12-06 found ten more such choices and moved them; the audit of 2026-12-14 four more, O3-c: `classify.cornersSide`, a corner off a face's plane only by rounding; `pipeline.crossingAlong`, two segments on one line or parallel; `in_face.drawnSide` (then `sliverOf`), an edge with no lift; `classify.sectionInto`, a section piece running across the faces' line, step 4; `tessellate.foldAt` moved there too (2b302be1) and back to the placement's band (find kl, 2026-12-16): a fold sends the face back to be refined, as the triangulator's touch at the same band does, a reading within the band, not a choice that refuses nothing, and to the largest band a real wedge 9e-8 across at its tip was pruned from the caps alone, the mesh open; the overlay's `upperHalf` and `leavingSide` left to the order predicate that replaces the half test, O1-a, `leavingSide`'s band being an error bound on its samples). The band can be the rounding because every reach is fixed once vertex–vertex is done (asserted in `pave.run`): Segal's 1986 system needed one as wide as the largest vertex tolerance, which grew after decisions were taken (research/consistent-tolerances.md) |

---

## 12. Running it: caches, hashes, tools, performance

Things no book covers because they belong to a library in use.

**Derived data.** A body is immutable once returned, so anything computed from it can be
cached beside it without ever going stale: per-face AABBs and UV boxes, the face BVH, the
tessellation for a given `Resolution`, the edge polylines. `Body.derived` holds them,
built on first use, dropped with the body. The viewer casts a ray at every pointer move
and asks for the mesh at every redraw; both must be answered from the cache, not rebuilt.

**Content hash.** `body.hash()` is a 64-bit hash of the canonical serialization (the body
JSON's byte stream). KupCAD's DAG cache and export fingerprints can use it in place of
hashing a mesh; the determinism test compares it; two bodies built from the same inputs
on different machines must hash alike.

**Scale guard.** `f64` carries about 16 significant digits; a `zone` of 1e-5 mm on a model
whose coordinates reach 1e9 mm is below their representable spacing and every predicate
of tier 2 degrades. The rule is a ratio, `zone ≥ magnitude · 1e-12` with the magnitude the
largest coordinate of the body's vertices or of its circles' and ellipses' points, which
are computed at that size (`Circle.coordinateReach`: along each axis the centre's and the
radius by the axis's share of the circle's plane, so a cylinder's height is not added to by
its radius; find lh; about 64 ulp, with a digit of margin): a part a
kilometre from the origin passes at `zone = 1e-5` and fails at `1e-8`. The checker applies
it at its geometric level, so every built, moved or loaded body is caught with both numbers
in the finding (`too_large_for_tolerance`, 2026-11-09, research/opengeometry.md §1), the
interner refuses a point or circle past it as a body is built (a sketch's circles, welded
by the overlay, at their records), and
`input.scale` applies it to sizes before anything is built; the fix is the host's (scale
the model or raise the tolerance), as SMLib's decade table implies.

**Trace.** Every operation can be run with `options.trace` set to a sink (`Trace`: a
context and a `write(context, operation, phase, body_json)` function), which receives the
operation's arguments first (`arguments`: the inputs that are not bodies, as JSON of
plain data, for a replay), then the body as JSON after each phase (`io/trace.zig`;
`transform` reports `mapped` and `checked`, a boolean will report `paved`, `imprinted`,
…), so a failing boolean is inspected as a sequence of valid bodies rather than a stack
trace (Stroud: "print or draw any entity", S p.605) and rerun from its inputs. Locus
writes no files (§4's targets); the host does: KupCAD's `kupcad dev brep-trace <script>`
writes `001-transform-arguments.json`, `002-transform-mapped.json`,
`003-transform-checked.json`, … beside the script; the playground can later load a trace
and show each phase.

**Fixtures.** Body JSON fixtures carry a format `version`; they are regenerated only by
`zig build test -Dupdate-snapshots` and the diff is reviewed like code, as KupCAD does
for its example snapshots. A fixture that changes without a geometry change is a
determinism bug.

**Performance.** Measured, never assumed (the project's rule). `test/bench/` times, on
fixed inputs: a 1,000-face planar boolean, a 100-face quadric boolean, tessellation of
10,000 faces, a ray cast on a 10,000-face body (budget: well under a millisecond from the
cache, since the viewer calls it per pointer move), STEP export of 1,000 faces, and a
`compact()` of 1e6 entities. Budgets are set from the first measurements and the suite
fails on a regression of more than 20% (`zig build bench`, each case timed over about a
tenth of a second's repetitions and reported per repetition). In CI a laptop's budgets say
nothing of a shared runner's speed, so the gate is the commit before: the Benchmark job
builds the suite at it and at the pushed commit, runs both alternately on one runner seven
times, and fails a case whose median is more than 20% over its median before
(`core/scripts/bench_compare.zig`; Leo, 2026-11-14, after the prism union went from 370 to
870 ms unseen). Beside it, the production-grade budgets (M5 entry gate): `zig build budgets`
measures named workloads in ReleaseSafe, box ×1000, the 2,000-face polyhedron, 64 pegs on
a plate and the edge matrix's full tier, each in processes of its own, and fails on one
whose median wall clock or peak memory (bytes held at once through a counting allocator;
the matrix's resident set) is past its budget in `test/bench/budgets.txt`, set from the
measurements at M5's entry with the margins that file explains. And each night Locus is held
beside OpenCascade (`pnpm check:locus-speed`, `core/scripts/locus-vs-occt.py`; Leo,
2026-12-30): the same shapes at two sizes on one runner, judged by the ratio of the times,
of the peaks and by the growth between the sizes, with a limit over OpenCascade's only
where a case is known to lose and the script says why. Algorithmic choices in this plan (BVH culling,
grid welding, edges-first meshing) are the ones that remove quadratic behaviour; constant
factors wait for the profiler.

**Complexity guards** (2026-12-07, research brepkit-foundations idea 9). The hot loops
count their steps in `work.zig`: the paves' candidate pairs and merge searches, the
overlay's cut passes, pair tests, curves asked where they meet, face gathering, nesting and
smooth vertices, the corners of an offset's regions a nearer point is looked for and the edges asked
how near a cut they lie, the weld
set's neighbours, the chain programme's runs asked, the rays and the faces they meet, the
triangulator's steps, the BVH's visits, the walks over a body's lists, the checker's
pairs, the hull's steps. Counting is on in test builds only (`builtin.is_test`): elsewhere `work.add` is an
empty inline function, so no host build carries it and the bench is unchanged; the Euler
operators' structural check after each step, which runs in tests and Debug alone, leaves
the counts as it found them. `complexity_test.zig` runs each operation at a size and at
four times its elements (the union of two prisms, a plate joined to a sheet of pegs,
sketches of many islands, of many holes and of many overlapping discs, the checker, the
mesh and a point's rays on a plate of many holes, the hull of points on a sphere, a star
polygon's triangulation, a tree's queries) and holds each counter's ratio under 8 where
the work is linear or `n log n`, above zero at both sizes; an overlay of lines alone (the
prisms, the pegs, the islands) counts no work for smooth vertices at all (`expectNone`).
The loop known to do more (Lawson's flips near a circle) is held under 20, so none
grows worse; each is listed in the test with its measured ratio, a finding to fix. Fixed
when the guards were written: the shells' sense measured the body's whole box once a
shell (`integrals.shell` walks the shell's own corners), the paves' balls
of tied crossings asked every pair (`ballsOf` asks a grid's neighbours, in the same
order), and the overlay's label seeds and face holes were looked for from the start for
each component and face. Fixed after: the overlay's nesting tested each hole's ray against
every segment (`nestCycles` searches a tree of the segments' boxes nearest the vertex
first and stops once the next box lies west of every hit kept and of their ends; the hits
kept are folded by `consider` in the segments' order, so the hit is the scan's to the bit,
whether or not `consider` is a total order: a pruned segment crosses west of every kept
hit and shares no vertex with one). And the triangulator's crossing check bucketed long edges in every cell of
their boxes and its sweep's status was an array, moved at each insertion and searched
end to end where rings touch (Shamos–Hoey and a treap, `spatial/treap.zig`, whose
removal goes by the edge, not by a search; the star from 3.3 million steps to 135,000). And the overlay's broad phase swept along x alone, a grid of rings asking every
pair of a column (`boxPairs` and `vertexPairs` sweep along x with the boxes crossed in
an interval tree on y, and sort the pairs found, so `cutPair` and `cutAt` are asked the
same pairs in the same order as before, each bound compared as it was rounded; since
2026-12-30 less the pairs of two lines, or of a line and a vertex, of which one lies all to
one side of the other's line, more than twice the reach from it: a star's long slanted sides
have boxes that hold hundreds of others'). Each of these indexes is built only past 32 elements (`SCAN_MOST` in overlay.zig
and triangulate.zig): under it the scan, which asks the same pairs in the same order
(the tests compare the two), costs less than building them, and most overlays and faces
are a few edges (the bench's pegs make 12,854 overlay passes of 5 edges on average; built
every time, the indexes made that case 20% slower). And a face's loop walked once for each vertex or piece
asked of it in the boolean (the union of two prisms' walks 9.7 times for four times the
sides), each question now a search of what the face keeps found once: the paves' `Rim`
(its edges sorted with their places in the walk, its corners) with the edges whose paves
hold a merged vertex (`meetAt`, `ownBlock`, `blocksOnBoth` in the walk's order), a face's
pave blocks in its plane in a tree (`InPlane`, for `crossesInPlane` and `apartInPlane`,
the blocks near a block in the walk's order), the face's edges in trees for the foot of a
vertex inside it (`featureSize`) and for `overlap.nearest`, with each face's corners
sorted: the same decisions, refusals and their order as the walks. And the checker's holes of a face
each against the others (9.3 times) and its vertices apart swept along x alone (`n^1.5`):
each hole asks two trees for the holes before it whose box holds its first point or whose
first point its box holds (a planar loop's box its vertices and its arcs' whole circles,
an ellipse's and a spline's likewise, their loops asked by how far they turn about the vertex,
`topology/winding.zig`), each vertex a grid for
those within the zone, in the order along x: the same findings in the same order.
`topology/` may import `spatial/`, the other half of its layer. And quickhull's
bookkeeping (17.2 times on a sphere's points): the next face from a priority queue in the
scan's order, the removed faces' points placed again once each, and a round stitching
only its new faces: the same hull, faces in the same order, and the same band decisions
(`shaped_at_band`, `near`, `passedAtBand`), compared with the old on 65,800 point sets. And its
merge of a flat end's triangles (cubic: eight times as long for twice a drum's points): of two
faces merged the smaller is measured, from the planes the larger keeps, and the smaller's
neighbours alone are asked again unless it brought a plane (`hull_faces.Merging`). And a ray's meeting
with a face of many holes, which walked the face's loops for its edges' distance and again for
the crossing count (15.6 times for four times the holes): the
face index keeps each face of many edges in trees (`FaceEdges.buildForRays`), the count
over the lines' and arcs' images the ray from the point crosses (an arc's box its whole
circle), each edge's box holding the side the face is drawn with there. The same places as the walks. A face's
trees are built the first time a ray asks of it, not with the index (built at once, 5% of
the union of two 1000-sided prisms went to faces no ray met): published once by a
compare-and-swap, so threads sharing one index each see the trees whole, a thread that
built a copy too late frees it, and no answer hangs on which thread built first. And the
teeth of combs, gears and turned rows, each asked of every other (2026-12-31, finds uv to uy):
two planar faces' marks off either face's box are in no piece, and two too far apart along the
faces' line for the angular tolerance are not compared (`planar_faces.meet`, `Along.places`), and
no two on either side of a gap that all of them pass outside a face are asked together
(`planar_faces.closedBetween`); two
rings, or a ring and a side, past every limit by their heights and radii are not measured
(`distance.beyondCircles`, `beyondCircle`). Each passes over only what the full scan reads
clearly apart.

**CI.** Locus's own `zig build test` runs in Debug and ReleaseSafe on Linux, macOS and
Windows, and under wasmtime for `wasm32-wasi`, in KupCAD's workflow; allocation-failure
and determinism tests on every run; the benchmark against the commit before on every push
and pull request; the fuzz harness for a fixed budget nightly.

**Readiness.** A `kupcad dev brep-readiness` report runs every example and documentation
snippet with `engine: :brep` and lists, per script, the features still refused; each
milestone's exit criteria name the examples that must newly build. It ends with the
case rig's ladder (§9.3): each tier's counts of pass, fail, crash, hang and refused by
design, with its frontier.

## 13. Risks

- **Tangent and coincident configurations** are where every kernel still breaks (SMLib
  `KNOWN_ISSUES.md`, OCCT's and SolveSpace's issue histories). Mitigation: detect them
  first by surface comparison, imprint rather than intersect, and keep the corpus.
- **Tolerance stacking** across approximated curves and pcurves in chained booleans.
  Mitigation: gaps are measured, not assumed, and the checker fails a result that exceeds
  `zone`; `approx = zone/2` leaves room for one re-approximation.
- **Arcs in the exact tier**: arc–arc intersections are constructed, so 2D combinatorics
  over sketches with many tangent arcs depend on welding. Mitigation: weld immediately,
  and treat tangent arcs as a corpus case.
- **Determinism across platforms** depends on `libm` only in constructions; a welded
  construction that lands on the far side of a tolerance boundary on one platform would
  change topology. Mitigation: the determinism test runs in CI on Linux, macOS and
  Windows; tolerance boundaries are far from constructed values in the fixtures.
- **Scope**: the "later/never" lists are the defence.
