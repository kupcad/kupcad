# Locus

Locus is an exact boundary-representation (B-Rep) solid modelling kernel in Zig: the
engine behind KupCAD's `engine: :brep`, and a library of its own. Nothing in Locus imports
KupCAD.

**Status (2026-12-27): M0 to M4 done, M5 being prepared.** Locus is a Zig package of its
own (`build.zig`; `zig build test`, also under wasmtime; `zig build check` for
wasm32-freestanding), pure Zig over `std`. It makes the primitives, extrudes and revolves of
sketches of lines and arcs, sketch booleans, offsets and hulls, hulls of points, booleans of
solids with planar faces, plane sections, meshes, measures and STEP files. Booleans of curved solids
are M5, and refused until then (`supports`). `architecture.md` §10 has the milestones; its §2
says what the first attempt taught.

**Changing Locus? Start with [`developing.md`](developing.md):** the steps from a bug to a merged
fix, who decides what, where a test goes, the traps, and the checklist before a review.

**`architecture.md`** is the plan, to be searched rather than read through: goals and
non-goals, the state of the code, the principles as concrete rules, the package layout, the
geometry and topology model, the tolerance and robustness policy, each operation's pipeline,
naming, the checker and the test strategy, the milestones, and the decisions with their
reasons.

## Rules for changes

1. No raw pointers between entities: typed indices into arenas, always.
2. No global state; the allocator and the optional `Parallel` come from the caller.
3. No hard-coded epsilons: every comparison goes through the body's `Tolerance`
   (`zone`, `xsect`, `approx`, `angle`, `param`); `math.EPSILON` only guards division by
   zero.
4. Every traversal is bounded by an entity count, never by a safety counter alone.
5. An operation returns a valid body or an error naming the entity; it never repairs its
   own result and never returns a stand-in.
6. Inputs are never modified; on any failure nothing stays allocated.
7. Tests first, from the books' worked examples; every operation's tests end with the
   checker and the property suite (`architecture.md` §9).
8. Deterministic: strict `f64`, no FMA in decisions, iteration by index; a retry picks
   the next direction from a table, never a random one.
9. Every public function documents what it assumes, returns, how it fails and what it
   costs; it takes a `*Diagnostics`, honours `Limits` and the cancel flag.
10. Ideas from other kernels, never their code: OCCT (LGPL), SolveSpace (GPL), SMLib
    (proprietary) and libfive (MPL) are read, not copied. Shewchuk's public-domain
    predicates are ported.
11. A KupCAD script means the same on both engines: same options, same results, same
    refusals (`architecture.md` §9.3). A feature is flipped on in `supports` only after
    KupCAD's parity and invariants tests cover it on both engines.
