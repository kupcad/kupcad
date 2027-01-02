# Contributing to KupCAD

This page is the way in: what is where, how to build and test it, where a given kind of change
goes, and what a pull request needs. It copies nothing from the deeper documents; each section
links to the one that says more.

Not everything is a change to this repository:

* **A bug or an idea:** [open an issue](https://github.com/kupcad/kupcad/issues), with the script
  that shows it and what `kupcad --version` prints.
* **A security problem:** by mail, as [SECURITY.md](SECURITY.md) says, not as an issue.
* **A part or a helper written in KupCAD:** the [catalog](https://github.com/kupcad/catalog) and
  its [CONTRIBUTING.md](https://github.com/kupcad/catalog/blob/main/CONTRIBUTING.md).
* **The guides and the reference at docs.kupcad.org:** the
  [docs repository](https://github.com/kupcad/docs); every page has an "Edit page" link.

## The map

```mermaid
flowchart TD
    subgraph core ["core/ (Zig)"]
        direction TB
        lang["frontend/ · compiler/ · vm/ · stdlib/<br/>a script to bytecode, run on the VM"]
        tools["tools/ · pkg/ · session/ · preview/<br/>fmt, lint, doc · packages · watch · preview frames"]
        kernel["kernel/<br/>one interface over two engines"]
        manifold["vendor/manifold (C++)<br/>meshes"]
        locus["src/locus/ (a Zig package of its own)<br/>exact B-Rep"]
        exporters["exporters/<br/>STL · 3MF · glTF · OBJ · STEP · SVG · DXF"]
        lang --> kernel
        lang --> exporters
        kernel --> manifold
        kernel --> locus
    end

    cli["kupcad<br/>main.zig, cli/: the commands, the language server"]
    wasm["kupcad.wasm<br/>wasm.zig"]
    lib["libkupcad<br/>capi.zig, include/kupcad.h"]
    core --> cli
    core --> wasm
    core --> lib

    subgraph packages ["packages/ (JavaScript, Svelte)"]
        npmcli["kupcad on npm<br/>the binary, installed by npm"]
        vscode["kupcad-vscode<br/>the VS Code extension"]
        desktop["@kupcad/desktop<br/>the desktop app (Tauri)"]
        wasmpkg["@kupcad/wasm"]
        playground["@kupcad/playground<br/>over @kupcad/editor, ui, files, protocol"]
        wasmpkg --> playground
    end
    cli --> npmcli
    cli -- "kupcad lsp" --> vscode
    cli -- "kupcad lsp" --> desktop
    wasm --> wasmpkg

    subgraph bindings ["bindings/"]
        ruby["ruby/<br/>the kupcad gem"]
        python["python/<br/>the kupcad package"]
    end
    lib --> ruby
    lib --> python

    subgraph repos ["Repositories of their own"]
        website["kupcad/kupcad.org<br/>kupcad.org, the playground"]
        pwa["kupcad/kupcad.dev<br/>kupcad.dev, the browser IDE"]
        docs["kupcad/docs<br/>docs.kupcad.org"]
        catalog["kupcad/catalog<br/>parts written in KupCAD"]
    end
    playground --> website
    playground --> pwa
    playground --> docs
    cli -- "checks every example" --> docs
    cli -- "kupcad test" --> catalog
```

Inside `core/` an arrow is the way a script goes: run to a model, which an engine builds and an
exporter writes (the tools only read it). Below it, an arrow points from a thing to what is built
from it or runs on it. Everything that knows the language or geometry is in `core/`; the
rest are ways to reach it.

| Directory | What it holds | Read |
|---|---|---|
| `core/` | The language, the VM, the geometry engines, the exporters, the CLI and the language server, in Zig. Builds the `kupcad` binary, `kupcad.wasm` and libkupcad. | [core/docs/architecture.md](core/docs/architecture.md): the pipeline, the memory model, the layers of `src/`, the limits, how each thing is tested. [core/docs/README.md](core/docs/README.md): the language as specified. |
| `core/src/locus/` | Locus, the B-Rep kernel: a Zig package of its own, which imports nothing of KupCAD. | [developing.md](core/src/locus/docs/developing.md) (how to make a change, start there), [its README](core/src/locus/docs/README.md) (the rules for changes) and [architecture.md](core/src/locus/docs/architecture.md) (the model, the tolerances, each operation's pipeline, the decisions). |
| `core/vendor/` | The C and C++ libraries built in: Manifold, oneTBB, Draco, HarfBuzz and SheenBidi as git submodules, and those kept as files. | [core/THIRD_PARTY_NOTICES.md](core/THIRD_PARTY_NOTICES.md) |
| `packages/` | The front ends, in JavaScript (typed by JSDoc) and Svelte: the VS Code extension, the desktop app, the playground and the pieces they share. | [packages/README.md](packages/README.md): the packages and their conventions. [packages/architecture.md](packages/architecture.md): how they fit. |
| `bindings/` | The Ruby gem and the Python package, over libkupcad's C API ([core/include/kupcad.h](core/include/kupcad.h)). | [bindings/ruby](bindings/ruby/README.md#development), [bindings/python](bindings/python/README.md#development) |
| `examples/` | Models in KupCAD. Each is also a test: built, measured and exported on every run. | [examples/README.md](examples/README.md) |
| `scripts/`, `core/scripts/` | The version bump, and the checks of exported files against other tools' readers. | The [README](README.md#developer-notes)'s notes on releasing |

## Setting up

You need the versions in [`.tool-versions`](.tool-versions) (Zig and Node for anything; Python for
the export checks and the Python package; Rust for the desktop app only) and `pnpm`.

```sh
git clone --recurse-submodules https://github.com/kupcad/kupcad
cd kupcad
pnpm install
cd core && zig build                # -> core/zig-out/bin/kupcad
./zig-out/bin/kupcad build ../examples/standoff.kup -o /tmp/standoff.stl
```

A checkout without its submodules doesn't build: `git submodule update --init --recursive` gets
them. To try a front end on your build, `pnpm dev:vscode`, `pnpm dev:playground` or
`pnpm dev:desktop` from the root, as the [README](README.md#build) says.

## Testing

Run what covers your change before you open a pull request. CI
([tests.yml](.github/workflows/tests.yml)) runs all of it on Linux, macOS and Windows.

| You changed | Run, from the root |
|---|---|
| Anything in `core/` | `pnpm test:core` (the whole Zig suite, Debug). A subset: `cd core && zig build test -Dtest-filter="Lexer:"`. |
| What the browser build reaches (`wasm.zig`, the VM, the exporters) | `pnpm test:wasm`, which needs [wasmtime](https://wasmtime.dev) |
| `core/src/locus/` | `pnpm test:locus` (Locus alone), then `pnpm test:core` (KupCAD on it) |
| The language: syntax, the formatter, the linter | `pnpm check:examples` too (the fuzz corpus stays formatted and lint-clean) |
| The VM, the compiler or a built-in on a hot path | `cd core && zig build bench-language -Doptimize=ReleaseSafe` (the scripts in `core/bench/language` timed against their budgets). CI times them at the commit before and at yours and fails a script more than 20% slower. |
| The language, to see whether the tests would notice if your lines broke | `python3 core/scripts/lang-mutants.py run --since origin/main --out FOLDER`, once committed: it breaks each line you changed, one at a time, and lists the breaks no test fails on. Write the test, or see that the break changes nothing anyone could notice. It gates nothing. |
| An exporter | The check for its format: `pnpm check:gltf`, `check:3mf`, `check:step` or `check:drawings`. They read the files with other tools (the Khronos validator, lib3mf, OpenCascade, ezdxf), installed from `core/scripts/requirements.txt`. |
| A boolean in Locus | `pnpm check:locus-step` (its results read by OpenCascade) |
| Locus's speed or memory | `pnpm check:locus-speed` (both beside OpenCascade on the same shapes) |
| Locus, before a pull request | `pnpm test:locus:all`: its suite, the edge matrix's full tier, the suite on wasm32 and the OpenCascade check, all in parallel. It finds the machine's cores and leaves two free; `pnpm test:locus:all --jobs 6` (or `KUPCAD_TEST_JOBS=6`) sets the workers. Needs wasmtime and `core/scripts/requirements.txt`. |
| Anything in `packages/` or `scripts/` | `pnpm check` (lint, format, types), `pnpm test:packages`, `pnpm test:scripts`; `pnpm test:browser` for the viewer and the playground |
| `capi.zig` or a binding | `cd core && zig build lib -Doptimize=safe`, then the binding's own tests, as its README says |

A passing run of the Zig suite prints nothing but its summary. Some tests compare with a snapshot
(the examples' measures in `core/src/examples.snap`, the linter's output in
`core/src/tools/lint/snapshots/`): when a change is meant to move one,
`cd core && zig build test -Dupdate-snapshots` rewrites them, and the diff goes in the commit.

The nightly job ([nightly.yml](.github/workflows/nightly.yml)) fuzzes each target, and runs the
suites built ReleaseFast and under GC stress. `cd core && zig build test -Dgc-stress` runs the
second here, the thing to do after a change to a native function or to the GC.
[core/docs/architecture.md](core/docs/architecture.md) §12–23 says what each kind of test holds.

## Where a change goes

Paths are under `core/src/` unless they start elsewhere.

| To | Change | And |
|---|---|---|
| Add or change a built-in function or a shape's method | `stdlib/manifest.zig` (the table the compiler, the completions and the linter read), and its code in `stdlib/primitives.zig`, `stdlib/methods/` or `stdlib/paths.zig` | Tests in `vm/vm_cad_test.zig` or `stdlib/`. On both engines it means the same or is refused by one (`kernel/parity_test.zig`). `pnpm build:core:grammar` puts the name into the editors' highlighting. |
| Add a method to `Array`, `String`, `Map`, `Math`, … | `stdlib/classes/<class>.zig`: a typed Zig function, made a native by `wrapMethod` or `wrapGlobal` (`stdlib/classes/common.zig`) | Tests in `vm/vm_collections_test.zig`, `vm/vm_strings_test.zig` and their neighbours |
| Change the syntax | `frontend/lexer.zig`, `frontend/parser.zig`, `core/ast.zig`, `compiler/` | The formatter (`tools/fmt/formatter.zig`) prints it, the fuzz corpus (`frontend/fuzz_corpus/`) has it, and `pnpm build:core:grammar` regenerates the grammars |
| Add a lint rule | `tools/lint/rules/<rule>.zig`, a field of `Linter.RuleSet` named by its id (`tools/lint/linter.zig`) and its level in `tools/lint/config.zig` | A snapshot in `tools/lint/snapshots/` |
| Add an export format or change one | `exporters/format.zig` (the formats and what each needs), the writer in `exporters/3d/` or `exporters/2d/` | A test that reads the file back, and the format's check script in `core/scripts/` |
| Add a geometry operation | `kernel/kernel.zig` (the interface), the drivers in `kernel/engines/manifold/` and `kernel/engines/brep/`, its node in the geometry graph (`vm/dag.zig`) | `kernel/parity_test.zig` and `kernel/invariants_test.zig` |
| Work on the B-Rep kernel | `locus/src/` | Read [developing.md](core/src/locus/docs/developing.md) first: the steps, who decides what, the checklist. When it can do more than before, the fuzzers, the checks beside OpenCascade and the docs website learn of it [too](core/src/locus/docs/developing.md#when-the-kernel-can-do-more) |
| Add or change a `kupcad` command | `main.zig` (the list of commands) and `cli/<command>.zig` | The usage in the [README](README.md#usage) |
| Change the language server | `cli/lsp.zig` and the `cli/lsp_*.zig` beside it | `cli/lsp_test.zig` drives a server in process |
| Change what a front end receives (a preview frame, a finding, the parameter schema) | `preview/frame.zig` (and its `PROTOCOL_VERSION`), `tools/lint/finding.zig`, `tools/doc/extractor.zig` | `packages/kupcad-protocol/src/types.d.ts`, field for field, and its fixtures |
| Change the C API | `capi.zig` and `core/include/kupcad.h` | `capi_test.zig`, and both bindings |
| Change a front end | Its package under `packages/` | A changeset when the package is published by Changesets ([.changeset/README.md](.changeset/README.md)) |

Three tests hold the structure, and fail with a message that says what to do:

* **`layering_test.zig`:** each directory of `core/src/` is a layer that imports only the layers
  below it. The table is in [core/docs/architecture.md](core/docs/architecture.md#source-layout);
  a change to the layers changes both.
* **`registration_test.zig`:** tests live in `*_test.zig` files beside what they test, and each
  is imported by `root.zig` (or `main.zig`, or Locus's `root.zig`). One that isn't would pass by
  never running.
* **`examples_test.zig`:** a model added to `examples/` is listed in `core/build.zig`
  (`EXAMPLES`) and gets its line in the snapshot.

## Conventions

* **Zig** is formatted by `zig fmt`. A file starts with a `//!` comment saying what it holds;
  its named constants come right after the imports, not between functions. A test's name starts
  with its area (`"VM: ..."`, `"KupCAD Lexer: ..."`), which `-Dtest-filter` can match.
* **A test that provokes a warning on purpose** calls `test_support.expectWarnings()` first, so
  a warning that does appear in a run is a real one.
* **JavaScript and Svelte** follow [packages/README.md](packages/README.md#working-on-them):
  JSDoc types checked by `tsc`, oxlint and oxfmt, all run by `pnpm check`. Python scripts pass
  `ruff`.
* **The two engines agree.** A script means the same on Manifold and on B-Rep: the same options,
  the same result, the same errors. What one engine can't do yet is a `NotImplementedError`,
  never a different shape.
* **KupCAD is not Ruby.** It reads like Ruby and differs on purpose (blocks, lambdas, `private`,
  calls on `self`): the docs' [Differences from Ruby](https://docs.kupcad.org/reference/language/ruby-differences/)
  lists them. A change that makes one of them "more like Ruby" needs an issue first.
* **A change to the language is documented with it:** in
  [core/docs/README.md](core/docs/README.md) here, and in the reference of the
  [docs repository](https://github.com/kupcad/docs), which checks its examples against a
  released `kupcad`.
* **Docs** are British English (colour, centre), terse and in the present tense. Identifiers
  stay as the language spells them (`color:`, `center`).

## A pull request

1. For anything larger than a fix, open an issue first, so the design is agreed before the code
   is written.
2. Branch from `main`. Keep a pull request to one change, with the tests that show it.
3. Run what the [Testing](#testing) table names for your change.
4. Say what changed and why in the description. The
   [template](.github/PULL_REQUEST_TEMPLATE.md) has the checklist.
5. Sign the [Contributor License Agreement](.github/CLA.md): CLA Assistant asks on your first
   pull request, and it covers the later ones. KupCAD is dual-licensed (AGPL-3.0 and
   commercial), and the agreement is what lets your contribution be in both; you keep its
   copyright. The [License FAQ](LICENSE-FAQ.md) says more.

Everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md).
