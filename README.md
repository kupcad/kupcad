# KupCAD is a high-level, expression-based parametric CAD language [![Tests](https://github.com/kupcad/kupcad/actions/workflows/tests.yml/badge.svg)](https://github.com/kupcad/kupcad/actions/workflows/tests.yml)

KupCAD (`.kup`) is a Ruby-inspired, method-chaining language for parametric CAD. Scripts run on a
custom Zig bytecode VM and build geometry through two engines: [Manifold](https://github.com/elalish/manifold)
for fast mesh CSG and previews, and the native B-Rep kernel (Locus, in progress) for exact STEP output.

* Language reference and standard library: [core/docs/README.md](core/docs/README.md)
* Runtime, memory model, limits and sandboxing: [core/docs/architecture.md](core/docs/architecture.md)
* Examples: [examples/](examples/)
* Contributing: [CONTRIBUTING.md](CONTRIBUTING.md), the map of the repository and where a change goes
* VS Code extension: [packages/kupcad-vscode](packages/kupcad-vscode/README.md)
* Ruby and Python: the [`kupcad` gem](bindings/ruby/README.md) and the
  [`kupcad` package](bindings/python/README.md), over libkupcad, the core as a C library
  ([core/include/kupcad.h](core/include/kupcad.h))

## Work in progress

The language, VM and Manifold path are usable; the B-Rep kernel (`core/src/locus`) and the viewport
webview are not finished. See the extension README for current limitations.

## Install

Each [release](https://github.com/kupcad/kupcad/releases) has the `kupcad` CLI for Linux
(x86_64 and arm64, glibc 2.28 or later), macOS (Apple silicon and Intel) and Windows (x86_64 and
arm64): unpack the archive and put `kupcad` on your `PATH`. `checksums.txt` has each archive's
SHA-256, and `THIRD_PARTY_NOTICES.md` in each archive lists the libraries and fonts built in.
The macOS binaries aren't signed: if macOS refuses to open one, run
`xattr -d com.apple.quarantine kupcad`.

## Build

Requires the Zig version in [`.tool-versions`](.tool-versions) (managed with `asdf`), Node 24 and
`pnpm`; vendored C++ libraries are git submodules.

```sh
git clone --recurse-submodules https://github.com/kupcad/kupcad
pnpm install
cd core && zig build                     # -> core/zig-out/bin/kupcad
zig build -Doptimize=ReleaseFast         # release build
zig build lib                            # -> core/zig-out/lib/libkupcad.*, include/kupcad.h
```

```sh
pnpm test:core                           # Zig test suite (debug build)
pnpm test:wasm                           # WASM tests via wasmtime
cd core && zig build test -Dtest-filter="Compiler Guardrail"   # a subset
```

A passing run prints nothing but the summary. A test that provokes a warning on purpose calls `test_support.expectWarnings()` first, so any warning that does appear is a real one.

To try the front ends from a checkout:

```sh
pnpm dev:vscode       # kupcad and the VS Code extension built, a VS Code window with it on examples/
pnpm dev:playground   # the core built to WebAssembly, the playground at http://127.0.0.1:4321/
pnpm dev:desktop     # kupcad built and bundled, the desktop app (Tauri, needs Rust) on examples/
```

The [extension's DEVELOPMENT.md](packages/kupcad-vscode/DEVELOPMENT.md#development), the
[playground's](packages/kupcad-playground/README.md#running-it) and the
[desktop app's](packages/kupcad-desktop/README.md#running-it) say more; [packages/](packages/README.md) has the rest.
The Ruby gem and the Python package test against the library `zig build lib` builds: their
READMEs' Development sections say how.

## Usage

```sh
kupcad build part.kup -o part.stl                  # export (stl | glb | gltf | 3mf | obj | step), --draco for GLB
kupcad build part.kup --param width=50 -f step     # inject parameters, pick a format (-p/-o/-f/-d short flags)
kupcad build part.kup -P bracket.json              # parameter values from a JSON object
kupcad build part.kup --bom bom.json               # also write the parts list (count, volume, mass)
kupcad build part.kup -o part.3mf                  # 3MF: each part once, placed per copy, with colours
kupcad build part.kup --split parts/               # one STL per part, as made, for printing
kupcad build part.kup --memory-limit 2GB           # cap the script's memory (else KUPCAD_MEMORY_LIMIT, else the project's)
kupcad build part.kup --timeout 30s                # cap the run's time (else KUPCAD_TIMEOUT; none without either)
kupcad check part.kup                              # lint
kupcad fmt part.kup                                # format
kupcad build part.kup -P bracket.json --watch      # rebuild on change, with parameter values
kupcad repl part.kup                               # run code line by line, with the script's variables and functions
kupcad doc part.kup                                # parameters + docstrings as JSON
kupcad pkg add hardware=github.com/user/repo       # add a dependency to kupcad.pkg.json
kupcad pkg install                                 # resolve, verify kupcad.pkg.lock, link .kupcad/pkg/
kupcad pkg doctor                                  # check the local package store
kupcad lsp                                         # language server over stdio (used by the extension)
kupcad dap                                         # debug adapter over stdio (used by the extension)
kupcad dev ast-dump|disasm|lex-dump|bench part.kup # compiler/VM tooling
kupcad dev brep-readiness|brep-trace|brep-corpus   # B-Rep engine readiness, trace, corpus
```

Every command exits 0 on success and 1 on any failure (bad arguments, unreadable files, syntax or
runtime errors, lint errors), so all of them are safe as CI steps. `kupcad --help` lists the commands
and `kupcad --version` prints the version. Environment variables:

| Variable | Purpose |
|---|---|
| `KUPCAD_HOME` | Package cache directory, an absolute path (default `~/.kupcad`; empty is unset) |
| `KUPCAD_VIEWPORT_PORT` | Preferred port for the LSP viewport WebSocket (default `9001`, falls back to a free port) |
| `KUPCAD_MEMORY_LIMIT` | Most memory a script may hold, as `512MB` or `8GB`, when `--memory-limit` isn't given; wins over the project's `vm_memory_limit` (empty is unset) |
| `KUPCAD_TIMEOUT` | Most time a run of `build` or `run` may take (each run under `--watch`), as `500ms`, `30s` or `2m` (a number alone is seconds), when `--timeout` isn't given (empty is unset) |

## Developer notes

```sh
# regenerate the sqlite translation
cd core && zig translate-c vendor/sqlite/sqlite3.h > vendor/sqlite/sqlite_bindings.zig

# shrink the wasm build, as the release does (not --all-features: it writes what engines can't
# read yet)
brew install binaryen wabt wasmtime
wasm-opt -Oz --enable-bulk-memory-opt --enable-nontrapping-float-to-int core/zig-out/bin/kupcad.wasm -o core/zig-out/bin/kupcad_min.wasm
```

To release, set the version with `pnpm bump patch` (or `minor` or `major`, counted as
`npm version` counts them, or the version itself, as `pnpm bump 0.2.0-rc.1`):
[scripts/version.js](scripts/version.js) writes it into every file that carries it (the core's
`build.zig.zon`, what `kupcad --version` prints, the npm packages', the VS Code extension's, the
desktop app's, the Ruby gem's and its `Gemfile.lock`, and the Python package's). Commit, and push a
tag of that version: `git tag v0.2.0 && git push origin v0.2.0`.
The Release workflow checks the tag matches all of them (`node scripts/version.js check 0.2.0`),
runs every test CI runs (`tests.yml`) on the tagged commit, publishing nothing until they pass,
builds the CLI on a runner of each system and architecture it ships for
(Linux, macOS and Windows, x86_64 and arm64), checks each binary there (its version, an example
built), builds the desktop app around each (`kupcad-desktop_<version>_<os>_<arch>`: a `.dmg`
on macOS, `.deb` and `.rpm` on Linux and an `.AppImage` for x86_64, a `_setup.exe` on Windows),
and publishes the archives, the installers and their checksums as the tag's GitHub release; a
tag like `v0.2.0-rc.1` makes a pre-release. The installers aren't signed yet: macOS and Windows
warn before they open one. The binaries ship without their debug information; each
platform's goes next to its archive as `kupcad_<version>_<os>_<arch>_symbols` (Linux's
`kupcad.debug`, macOS's `kupcad.dSYM`, Windows's `kupcad.pdb`), to turn a crash report's addresses
into files and lines. `core/scripts/package-release.sh` packages the binaries with their licenses
and symbols: given a folder per platform (`linux_amd64/kupcad`, `linux_amd64/symbols/`, ...), it
writes the same archives into a folder of your own. Once the GitHub release is out, the same
workflow publishes the npm packages at that version, with provenance (npm's trusted publishing
from `release.yml` in the `npm` environment): `@kupcad/wasm` carries the module built for the
release and shrunk by `wasm-opt`, tested in Node and in the playground in headless Chromium
first; a pre-release goes under npm's `next` tag. It publishes the Ruby gems and the Python
wheels too, each built and tested on its platform, to RubyGems.org and PyPI by their trusted
publishing (from `release.yml`, in the `rubygems` and the `pypi` environment).

## License

KupCAD is dual-licensed:

* **Open-Source:** Released under the [GNU Affero General Public License v3.0 (AGPLv3)](./LICENSE).
* **Commercial:** For proprietary integrations, closed-source SaaS backends, or enterprise support, see [kupcad.com](https://kupcad.com).

Two parts are MIT-licensed instead, so anyone can use them freely, in closed-source projects too:
[`@kupcad/protocol`](./packages/kupcad-protocol) (the shapes of what the core sends, for tools that
read KupCAD's output) and the [examples](./examples).

> **Note on Model Output:** 3D files (STL, 3MF, STEP) exported by KupCAD belong 100% to you and are **not** subject to AGPL copyleft terms.

For common questions regarding commercial usage and derivative works, read our [License FAQ](./LICENSE-FAQ.md) and [Contributor License Agreement (CLA)](./.github/CLA.md); to contribute, [CONTRIBUTING.md](./CONTRIBUTING.md).
