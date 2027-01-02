# Developing Locus

How a change to Locus goes from a bug to a merged fix. Read this page first, whole; it is
written for people and for coding agents alike. It repeats little: [the rules for
changes](README.md#rules-for-changes) are short and binding, and
[architecture.md](architecture.md) (`§` below) says why each thing is as it is. Don't read that
one from end to end: search it for the function you are about to change.

## The loop

```mermaid
flowchart LR
    repro["Reproduce<br/>smallest case, saved"] --> cause["Find the cause<br/>which question was<br/>answered wrongly?"]
    cause --> owner["Find its owner<br/>one function answers it"]
    owner --> fix["Fix it there<br/>and remove the copies"]
    fix --> measure["Measure<br/>what else changed?"]
    measure --> tests["Test<br/>the case, its neighbours"]
    tests --> list["The checklist"]
    list --> review["Review"]
    measure -. "sound results lost" .-> cause
```

1. **Reproduce.** Reduce the case and save it, a fuzz find as its `replay:` line. Run it turned,
   mirrored, far from the origin and with its input listed in another order: what changes the
   outcome is the best clue there is.
2. **Find the cause, not the place it showed.** Say in one sentence which question was answered
   wrongly, from what numbers. If you can't, you have a symptom. The checker's finding is often
   several phases after the mistake; `options.trace` dumps a boolean phase by phase (§12).
3. **Find the owner.** The table below. If two places answer the question, that is usually the bug.
4. **Fix it at the owner.** No repair after the fact, no special case for the reproducer, no wider
   band to make a test pass. If the right answer can't be known, refuse and name the entity.
5. **Measure what changed**, on many random cases, against the commit before: made to refused,
   refused to made, and results that differ. Judge them by a calculation of your own (a closed
   form, `f128`, exact fractions), never by the kernel's own measure.
6. **Test** the case and a small family of its neighbours, then go through [the
   checklist](#before-review).

Three finds with one cause are a class. Stop fixing them one by one: list every place that
answers that question, then fix the owner once.

## Words and limits

Lengths are in model units; KupCAD's default zone is 1e-5. Every limit comes from the body's
`Tolerance`, never from a number in the code (§6).

| Word | Means |
|---|---|
| zone | How far a point may lie from where it should and still be there. |
| `xsect` | 2 zones: nearer than this, two things meet; two points are distinct only past it. |
| gap | How far a vertex or an edge was built off its place; recorded, never grown to pass a check. |
| `off_face` | How far an edge's maker knows it lies off a face, within the tolerance too; the checker holds it to that, and nothing is decided by it. |
| `computed_at` | The size of the numbers a vertex's point was computed from; 0 for a point that was given. Its rounding is read at it. |
| band | The rounding of a comparison, read at the size of the numbers in it (`canonical.roundingAt`). |
| seam | Where a round face or a circle is split, only because faces are never periodic. |
| paves | The points where edges are cut, all decided before any face is split. |
| made / refused | The two honest outcomes: a body the checker passes, or an error naming the entity. |

A refusal's code says which: `at_tolerance` a distance too near its limit to call,
`below_feature_size` a wall or gap under the minimum, `pinched` a solid touching itself.

## The laws most bugs break

The full list is in §11. These come up in nearly every fix:

* **One owner per question.** Two calculations of one distance differ in their last bits, and near
  a limit one says yes and the other no. Call the owner; don't write the formula again.
* **D27: at the limit, refuse.** A distance within rounding of its limit is `at_tolerance`. Compare
  through `canonical.Comparison`, `incidence.Decider` or a sibling of theirs, not with a bare `<`.
* **D7: a seam decides nothing.** Moving where a circle is split may change no outcome.
* **D28: geometry comes from where it came from.** A result's plane or line is its operand's
  record, copied, not one fitted again to rounded points.
* **D6: exact predicates for 2D order**, tolerances for 3D "is it on it".
* **Order decides nothing.** Not the operands' order, not the listing of points, faces or edges,
  not the frame. A tie is broken by the geometry (`pointBefore` and its like), never by an index.
* **Refuse rather than guess.** A false refusal is a small bug; a wrong solid called valid is a
  large one.

## Who decides what

Look here before writing a comparison. Paths are under `src/`; the function's own comment says
exactly what it takes.

| Question | Owner |
|---|---|
| Is this distance under its limit, over it, or too near to call? | `geometry/canonical.zig`: `Comparison`, `verdict`, `either`, `both` |
| Are two lines, circles, planes or other surfaces the same one? | `geometry/canonical.zig`: `sameLine`, `sameCircle`, `samePlane`, … |
| Do two values tie? | `canonical.sameToRounding`, `canonical.tieToRounding` |
| Is a point on a plane, a curve or an edge, with the gaps? | `geometry/incidence.zig`: `Decider` |
| How high is a point over the plane of three corners? Which way does it face? | `incidence.CornersPlane`; `predicates.planeNormal`, never a cross product rounded at the first corner |
| How far apart are a point and a segment, or two segments? | `incidence.segmentDistance`, `incidence.segmentsNearest` |
| How far apart are a circle's arc and a segment, or two arcs? | `query/distance.zig`: `segmentArc`, `arcArc` |
| Which place of an edge, a part of its curve, is nearest a point? | `query/in_face.zig`: `nearestAlongEdge`; of a part of a curve, `curves.Curve.projectWithin`, never the whole curve's nearest taken to the nearer end |
| Which place of a swept or turned surface's part, a face's box, is nearest a point? | `query/in_face.zig`: `uvWithin`, by `geometry/surfaces.zig`: `Surface.projectWithin`; where it has none the face's edges have the nearest |
| Does a line or an arc keep within a limit of a feature, or of several, all along it, and how far off does it get? | `query/beside.zig`: `keeps`, `farthest`; never its ends and its middle. Of a face as far as it goes, `Region`; of its plane, past it too, `Feature.plane` |
| Near a feature at one end, does a line or an arc leave it, and come back? | `query/beside.zig`: `course` |
| Where do a line and a circle, or two circles, cross? | `geometry/meeting.zig` |
| Where does an edge end when its vertex is beside its curve's own point? | `topology/cover.zig`: `endsAtVertices`; `splineEndsAtVertices` for a spline whose control points may move |
| How far does an edge lie off its face, and how far may it? | `topology/check.zig`: `offFace`, and `onFace` for what needs no record; `Edge.off_face`, said by its maker (`sew.EdgeSpec.off`, `sew.FaceSpec.off`, `Builder.Facing.off`) and set by `cover.coverEdge` |
| How exact is a corner: was it given, or computed from larger numbers? | `Vertex.computed_at`, said by its maker: `topology/body.zig`: `computedOn`, `sketch/overlay.zig`: `computedOn`, `boolean/pave.zig`: `Filler.computedOn`; read by `Section.sideOf`, `check.extentOf`, `Overlay.source_size`, `hull.hullOf`, `offset.Band.cornerSize` and the sweeps' own scales |
| Does a revolution's axis lie in the profile's plane? | `construct/sweep.zig`: `ontoAxis`, by the axis's height beside the profile, never by an angle |
| Is a profile's line level with a revolution's axis, or across it? Which surface does a side lie on? | `construct/sweep.zig`: `levelProfile`, a run of lines at once, before anything is swept, and left oblique where level would bring its corners together (`keepApart`); `Sides`, one record per generator, taken where it holds the side's own rims; `Builder.sweptLines` for the generator; `centreArcs` for an arc about a centre beside the axis |
| Does a surface of revolution's frame name its generator's half-plane, where a place on it is sought? | The sweep makes it so (`construct/sweep.zig`: the profile's `ProfileFrame`), a move keeps it, and `io/body_json.zig`'s `onFrameSide` asks it of a file, for the range a face uses (`surfaces.Revolution.offHalfPlane`) |
| Is a parameter at a closed curve's seam? | `Tolerance.atSeam` in `tolerance.zig` |
| Which side of a line, a circle or a plane is a point on, exactly? | `math/predicates.zig` |
| Where do two planar faces meet? | `intersect/planar_faces.zig` |
| Which two of the points two planar faces share, not next to each other along their line, are asked together? | `intersect/planar_faces.zig`: `acrossPlaces`, for the overlap rules and the paves |
| Which edges of a face of many are near a plane, a box or a point that a pair of faces asks about? | `intersect/planar_faces.zig`: `Known`, the trees the overlap rules keep for a body's faces, and `Stretch`, the part of the planes' line near both faces; the answers are the scans' |
| Is a point in a face? In a solid? | `query/in_face.zig`; `query/point_in_body.zig` |
| Is a point on a body's boundary? | `point_in_body.zig`: `onBoundary` |
| Is a ray or a point at an edge of a face, and where does a face end beside an edge kept off its plane? | `query/in_face.zig`: `atEdge`, `drawnSide` (a ray's pass: `raycast.edgePass`, on the same side) |
| Are a ray's meetings with a body one place? Which side is it on between two? | `query/raycast.zig`: `onePlace`, `doubtful`; `Sides.between` |
| Which two features of a body are nearest? Does the body overlap or fold over itself? | `query/overlap.zig`: `nearest`, `refuseNear`, `refuseFolded`, `refuseCrossing`; two curved faces on one surface, `coverTogether` |
| Is a face beside another one the side of a corner that opens, or a thin wall? | `query/overlap.zig`: `Parted.joined` for two features within the limit (`parts`: each leaves the other, by `beside.course`), `Parted.endsSide` for the faces' rules |
| Which faces of a boolean's result on one plane become one? Would faces lie on another once joined? | `boolean/simplify.zig`: `oneFaces`; `intersect/planar_faces.zig`: `liesOver` (a hull's, convex and of no body yet: `construct/hull_faces.zig`: `lapped`) |
| Which triangles of a hull are one face, and in which of their planes? | `construct/hull_faces.zig`: `merge` |
| Which points are one point? | `spatial/weld_set.zig` in 2D; `spatial/intern_set.zig` for what a construction builds |
| Which things are one group, joined two by two? | `math/union_find.zig`, a group named by its least member |
| What of a body do some of its shells use? | `topology/extract.zig`: `Extractor`, with `geometry/extract.zig` |
| How do sketch edges cross, and what is inside? | `sketch/overlay.zig` |
| How far does an arc bow from its chord, and does it run half its circle, less or more? Is it its chord, or another arc over it? | `sketch/overlay.zig`: `bulge`; `halfTurnsOf`, and `halfTurnsTo` where a reading changes at the half turn; `chordOf` and `oneToZone` |
| How far is a point from an edge of a sketch, and is it inside its outlines? | `sketch/overlay.zig`: `InputEdge.distance`, and `InputEdge.crossedFrom` over the edges (`math/ray_crossing.zig`) |
| Is an outline shrunk past its middle, so that nothing is left of it? | `sketch/cells.zig`: `coversAll` |
| What part of an offset's region can bound nothing? | `sketch/cells.zig`: `Cell.cut`, and `Cell.leanOver` at a tooth's tip |
| Is a region of an offset cut, or does it go in whole? | `sketch/offset.zig`: `Band.settleCuts`, by `cells.findCrowded` |
| What order do edges leave a vertex in? | `sketch/overlay.zig`: `orderAtSharedVertex` and the sort over it |
| Which face does a hole lie in? | `sketch/overlay.zig`: `nestCycles` |
| Do two circles about one centre meet, and which is outside? | `sketch/overlay.zig`: `roundOneCentre`, and `roundOrder` by their radii, never by a rounded point of each |
| Does a sheet's boundary run one stretch of a line or a circle twice? | `sketch/overlap.zig`: `runTwice`, for the sheet's maker (`sketch/boolean.zig`: `refuseStrip`) and its rule |
| Does a vertex decide anything, or is it a seam or a smooth join? | `topology/smooth.zig` |
| Which pieces of a side become one edge? | `sketch/boolean.zig`: `mergePieces`; `geometry/runs.zig` |
| Where does a boolean cut its edges? | `boolean/pave.zig` |
| What order do the faces about an edge come in, an operand's and both operands'? | `boolean/about_edge.zig`: `Fans`, built once from the paves, and `pair` |
| Did a cut close a feature of an operand below the tolerance, and does the result keep it? | `boolean/pipeline.zig`: `refuseLyingOnOwn` where its faces close onto each other, `refuseCollapsed` where they close onto a line (`imprint.Collapsed`) |
| What does a shell enclose, how large is a face, and how far may the answer be off? | `topology/integrals.zig`: `shell`, `shellSense`; `moments` where it balances (a body's: `measure/mass.zig`'s `centre`); `bulge` and `arcLength` for one edge |
| What is an integral with no closed form, and how far off? | `math/quadrature.zig`: `integrate`, never a fixed number of points |
| Is a body valid? | `topology/check.zig`, by `check.run` |
| Where is an edge cut into chords, and how fine is a refined grid? | `mesh/edges.zig`: `discretizeRefined`, and `segmentsOf`, which a face's own lines ask too; `matchCusps` for arcs tangent at a vertex; `mesh/apart.zig` for an arc whose chord comes inside another edge |
| Which points of a face's grid does its polygon hold in a mesh? | `mesh/within.zig`: `Rows` for a grid, `holdsEach` for points in any order |
| Do the meshes of two faces near each other stay apart, and does the wall between them keep its thickness? | `mesh/walls.zig`: `find`; `mesh/tessellate.zig`: `Near` refines what does not, `Mesh.walls_off` says what stayed so |
| Which faces of a mesh may be in each other's way, and which are cut alike about one axis? | `mesh/neighbours.zig`: `pairs`, `reach`, `turnAlike` |
| Is a mesh valid? | `mesh/validate.zig` |

When you add an owner or move one, change this table in the same commit.

## Running it

From the repository root unless it says otherwise. Work in ReleaseSafe for anything long: it keeps
the safety checks and is many times faster than Debug.

| To | Run |
|---|---|
| Run some tests | `cd core/src/locus && zig build test -Dtest-filter="Offset"` |
| Run the suite in Debug | `pnpm test:locus` |
| **Run everything for Locus**, in parallel | `pnpm test:locus:all`: the suite, the edge matrix, wasm32, OpenCascade reading the results |
| See that KupCAD still works on it | `pnpm test:core` |
| Replay a fuzz find | `cd core/src/locus && zig build test -Dfuzz-replay=FILE -Dtest-filter="Fuzz replay"`. Give each find a file name of its own. |
| Fuzz | `cd core && zig build fuzz-run -Dfuzz-target=locus_solids -Dfuzz-minutes=3 -Doptimize=ReleaseSafe` (also `locus`, `locus_overlay`, `locus_circles`) |
| Ask a drawn family in every way | `python3 core/scripts/locus-probe.py run PROBE.zig` |
| Ask every operation against exact answers | `python3 core/scripts/locus-probe.py oracles` (`--seed 7` draws new cases) |
| Compare what two commits answer | `python3 core/scripts/locus-probe.py compare PROBE.zig origin/main` |
| See that the new tests fail without the fix | `python3 core/scripts/locus-probe.py without origin/main` |
| Try to break the tests of a changed band or tie | `python3 core/scripts/locus-mutants.py run --in-diff origin/main` |
| See that a test holds each condition a branch wrote | `python3 core/scripts/locus-conditions.py run --since origin/main --out FOLDER` |
| Rewrite the body fixtures | `cd core/src/locus && zig build test -Dupdate-snapshots`, then read the diff |

A filter that matches nothing passes. Look at the count of tests run, not only at the exit code.

A **probe** is a throwaway program of one Zig file that draws many cases, asks each turned, mirrored
and reordered, and measures the results in `f128` with its own calculation. Do not write the drawing,
the moves, the measures or the report again: copy `test/probe/example.zig` and use what
`test/probe/probe.zig` and `exact.zig` offer. What the probe finds becomes a small test; the probe
itself is not committed.

Four probes are kept: `sketches.zig`, `sweeps.zig`, `slices.zig` and `solids.zig`, one for each kind
of operation. Their answers are formulas, areas cut into strips (`regions.zig`) and convex solids
clipped by planes (`convex.zig`), never the kernel's own rules. `oracles` runs them with a fixed seed;
a wrong or invalid result fails, and so does a count of outcomes other than in
`test/probe/oracles.txt`, fewer refusals as well as more. A fix that means to change some writes the
file again (`--bless`), and its message says why. An operation whose rules change to allow more gets
its new shapes drawn there too. The nightly draws new cases as well.

The **edge matrix** (`fixtures/edge_matrix.txt`) holds the outcome of every near-limit boolean it
draws. A refactor changes no line of it. A fix that means to change some rewrites it
(`-Dedge-matrix-bless`) and its message names the cases and the rule.

## Where a test goes

| It shows | It goes in |
|---|---|
| One function, one rule | `*_test.zig` beside the file, imported by `root.zig` |
| A fuzz find and its neighbours | `fuzz_finds_test.zig`; its line in the "Fuzz finds" list of `fuzz_test.zig` |
| Same answer turned, mirrored, far out | The moves of `test_moves.zig`; `symmetry_test.zig` for a primitive |
| Same answer in another order | `test_reorder.zig` (2D), `test_renumber.zig` (3D) |
| Work grows no faster than it should | `complexity_test.zig`: it counts steps, not seconds |
| An index finds what a full scan does | `index_scan_test.zig` |
| A band is read at the right size | `band_size_test.zig` |
| A maker's results pass the checker | `producers_test.zig` |

Shared checks and measures are in `test_helpers.zig`. A good family is small and deterministic: the
reproducer's distances just under, at and just over each limit, in the moves. Draw random numbers
of a fixed width (`u64`, not `usize`), or wasm32 draws other cases.

## Traps

Each of these has cost a fix more than once:

* **A normal or a distance taken at the first corner.** On a long thin triangle it is off by many
  zones. Measure from the corner or end nearest the question.
* **Subtracting two large numbers that are nearly equal:** `d² − r²`, a crossing's place from two
  almost equal circles. Factor it, `(d − r)(d + r)`, or move the origin close by.
* **A band read at the wrong size.** It belongs to the largest number in the calculation, which
  may be the frame's distance or a radius, not the point's coordinate.
* **An arc of about half a turn.** Its ends don't say which half. Keep the turn it was given.
* **An angle near 0 or 2π.** The two are one place.
* **"The nearest pair" when a rule is about every pair.** The one returned can hide another.
* **The first of several equals.** It makes the result the listing's.
* **A loop over all pairs added inside a loop.** Tests are small, so nothing shows until a user's
  model is large.
* **A check skipped because "that can't happen here".** A body made by one operation is the operand
  of the next.

## Before review

Go through this before asking for a review, and say in the description what you found. Reviews keep
finding the same things; each one caught here saves a round.

- [ ] **The cause** is one sentence, and the fix is at the owner. No second copy of the question is left.
- [ ] **Each new test fails without the fix.** `locus-probe.py without origin/main` takes it out file
      by file and names the tests that never fail. A test of a rule also fails when the rule's limit
      is dropped or doubled.
- [ ] **Outcomes compared** with the commit before, on thousands of cases: how many went made to
      refused, refused to made, or changed. Every sound result now refused is explained.
- [ ] **Independent judge.** Areas, volumes and distances are checked by something other than the kernel.
- [ ] **Turned, mirrored, far out, reordered:** the same outcome, and the same corners.
- [ ] **Just under, at and just over** each limit, and at both ends of the size range: 1e-3 to 1e6.
- [ ] **Speed.** The new loop at 1,000 and at 4,000 elements, on the worst arrangement you can think
      of, not a random one. A counter in `complexity_test.zig` if it could grow.
- [ ] **Refusals** name the entity and the distance, with the code that fits, the same whichever
      order the cases are met in.
- [ ] **Changed expectations:** each says why the old one was wrong.
- [ ] **Comments and architecture.md** are true for the new code; dead code is gone.
- [ ] **The kernel can do more now?** Then the [three things below](#when-the-kernel-can-do-more).
- [ ] `pnpm test:locus:all` passes on exactly the commit, and the matrix differs only where meant.

## When the kernel can do more

A shape or an operation it takes now and refused before (a boolean of round solids, a fillet, a new
curve) is done when all of these know of it, in the same landing:

- [ ] **The fuzzers draw it.** `fuzz_test.zig` makes the new shape or operation, on its own and with
      those that were there, and judges the result by a rule of its own. The edge matrix gets its
      degenerate places, and `runtime_programs` its script form.
- [ ] **OpenCascade is asked too.** Results are read back (`pnpm check:locus-step`; `check:step` for
      what a script exports), a case in `core/scripts/locus-vs-occt.py` compares the volume, the time
      and the memory (`pnpm check:locus-speed`, nightly), and real parts that need it join
      `core/bench/brep-corpus/`.
- [ ] **The website says so.** In the docs repository, "The B-Rep engine today" (Engine settings) and
      the pages of the methods: what works now, what is still refused, with an example that
      `pnpm check:examples` runs there.

## Reviewing

Read the code before the author's explanation. Then:

1. Look for an input that breaks the rule, not for one that shows it works. Draw your own cases and
   seeds, not the author's.
2. Say for each finding whether the change brought it or the commit before did the same.
3. Say what you measured, what you only read, and what you didn't check.
4. End with a verdict: merge, merge after these fixes, or don't merge.

A defect that was there before doesn't hold a fix up. Record it with its reproducer and let the fix
land.

## The commit

One change to a commit, each passing by itself. The subject says what is now true ("a hull holds
its points however long and thin it is"), the body the cause, the rule, and any outcome or
expectation that changed. Ideas may come from other kernels, never code
([rule 10](README.md#rules-for-changes)).
