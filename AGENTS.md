# For coding agents

KupCAD is a programmable CAD tool: a language and its geometry engines in Zig (`core/`), and front
ends in JavaScript and Svelte (`packages/`).

Read, in this order, only what your task needs:

1. [CONTRIBUTING.md](CONTRIBUTING.md): the map, how to build, which tests cover which change, where
   a change goes, the conventions.
2. For the B-Rep kernel, `core/src/locus/`:
   [developing.md](core/src/locus/docs/developing.md), whole. It has the steps of a fix, who decides
   what, the traps, and the checklist to go through before review.
3. For the rest of `core/`: [core/docs/architecture.md](core/docs/architecture.md). For the front
   ends: [packages/README.md](packages/README.md).

The architecture documents are long. Search them for what you are changing rather than reading them
through.

Rules that hold everywhere:

* A change comes with the test that fails without it. Never change an existing expectation without
  saying why the old one was wrong.
* Report what happened: a test that failed, was skipped or was not run is said to be so.
* Don't edit `core/vendor/` as part of another change.
* Stage files by name. Don't rewrite commits that are pushed.
* Stop only processes you started, by their id, never by a name or a pattern. Delete only files you
  made.
