# Developing the KupCAD extension

How the extension is put together, how it finds and installs `kupcad`, and how to work on it.
What it does for its users is in [README.md](README.md).

## How it finds `kupcad`

The extension ships no binary: it runs the `kupcad` it finds, or installs one. In this order:

1. the `kupcad.serverPath` setting, whatever its version (a warning says when it is one the
   extension doesn't declare it runs with);
2. its own install, in VS Code's storage for the extension: the newest one there;
3. `kupcad` on `PATH` (`kupcad.exe` on Windows, by that name: a `.cmd` shim isn't run);
4. the monorepo's build at `core/zig-out/bin/kupcad`, only when the extension runs in
   development (F5 from a checkout).

Each of the last three is asked its version (`kupcad version --json`) and run only when it is in
the range the extension declares (`kupcad.core` in its package.json) and speaks its protocol, so
an old `kupcad` on `PATH` never runs under a newer extension. When none fits, the newest release
in range is downloaded from GitHub (a progress notification shows it), checked against the
release's `checksums.txt` before it is unpacked, and installed; if that fails, the message says
why and offers the releases page and the setting, and `KupCAD: Update CLI` tries again.
Within a window one start runs at a time: `KupCAD: Update CLI` or a server setting changed
during the first download waits for it, rather than downloading again. Windows installing the
same release at once each unpack it apart, and the first to finish installs it; an install
already there is kept.

Once a day the extension's own install looks for a newer release in range, and installs it and
restarts the server with it, or asks first when `kupcad.binary.autoUpdate` is off.
`KupCAD: Update CLI` (in the command palette, and in a `.kup` editor's title bar menu beside
Export…) looks at once, and installs what it finds without asking; the installs it replaced are removed, but for the one before
(another window may still run it). A newer release out of range says the extension needs
updating first. A `kupcad` from the setting, `PATH` or a checkout is updated where it came from.

Changing `kupcad.serverPath`, `kupcad.viewport.port` or `kupcad.memoryLimit` starts the server again with it.

## Security, in detail

* The language server evaluates documents on a read-only virtual filesystem: a `.kup` file cannot
  write to disk (`export_*`) just by being opened.
* A downloaded `kupcad` is checked against its release's `checksums.txt`, which catches a download
  broken on the way, and against its attestation, which catches a release replaced: GitHub keeps,
  by the archive's SHA-256, a SLSA provenance the release workflow signed with Sigstore
  (`actions/attest-build-provenance`), and the archive installs only when that is signed by
  `.github/workflows/release.yml` at the release's tag, through GitHub Actions, checked against
  Sigstore's trusted root (fetched by TUF from `tuf-repo-cdn.sigstore.dev`, kept in the
  extension's storage), as `gh attestation verify` checks it. Its files are taken from the
  repository's release downloads alone, and a download whose redirects end anywhere but GitHub
  and its storage (`objects.githubusercontent.com`, `release-assets.githubusercontent.com`) is
  refused.
* A script holds no more memory than `kupcad.memoryLimit` allows, so a model someone else wrote
  can't take the machine down by allocating without end.
* A debug launch (`src/extension/debug.js`) takes a script and its values and refuses any other
  attribute but those VS Code reads of every launch, `debugServer` among the refused: the kupcad,
  its options and its folder are the extension's. The manifest turns the extension off in an
  untrusted workspace.
* The viewport socket only listens on `127.0.0.1` and only accepts connections whose `Origin` is a
  VS Code webview. The viewer's page runs under a strict Content Security Policy: no script but
  its own (nonced), no inline style, and no network but that socket.

## How it is built

Two programs, built separately by Vite:

* **The host** (`src/extension/`, Node, in VS Code's extension host): `main.js` activates it,
  `binary/` finds or installs the `kupcad` it runs (`BinaryManager`, over pure modules: the
  version range, the releases list with its ETag, the archive's name per platform, its checksum,
  unpacking a `.tar.gz` or `.zip` with Node's zlib, the resolution order),
  `server.js` starts the language server (`LanguageServer`: the language client, its starts,
  restarts and stops one after another, the values every script was given sent again to a server
  that (re)started, the viewport's port from `kupcad/viewportReady`, and the server's
  `kupcad.preview` and `kupcad.setParams` commands), `viewer-panel.js` is the viewer's webview
  panel (`ViewerPanel`: it follows the editor to a script in a file and runs `@kupcad/protocol`'s
  preview host over VS Code's services, which tells the page the document shown and asks the
  server for its frame, gives the server the panel's values, saves a screenshot, and shows the
  script at a place a run named, its column of UTF-8 bytes counted as VS Code counts:
  `@kupcad/protocol`'s `characterAt`), `presets-file.js` reads (the file's format is `@kupcad/protocol`'s),
  writes and watches it (the panel lists, applies and saves them), `commands.js` exports (over
  `export.js`: `kupcad build`'s arguments, why a build failed; the formats are
  `@kupcad/protocol`'s `EXPORT_FORMATS`), `debug.js` has VS Code debug a script over `kupcad dap`
  (the launch checked, its values filled in, and why an adapter ended written in the `KupCAD`
  output), `@kupcad/protocol`'s `ScriptValues` keeps the values
  each script was given, which the server runs it with and an export builds it with, and
  `webview-html.js` writes its page's Content Security Policy. Built into `dist/extension.cjs`,
  the language client in it.
* **The page** (`src/webview/`, in the panel): `@kupcad/ui`'s `PreviewPanel`, which reads the
  server's frames from its socket itself (each run in its console too: what the script printed,
  its warnings and its error), themed by VS Code's colours (`vscode.css`);
  `bridge.js` is its host, over the webview's messages. Built into `dist-webview/`.

The model never passes through the host: a frame can be megabytes, and the page reads it from
the socket itself. The host and the page say the rest to each other in `@kupcad/protocol`'s
`HostMessage` and `ViewerMessage`, each side checking what arrives.

## Development

To try the extension from a checkout, from the repository's root:

```sh
pnpm install
pnpm dev:vscode
```

It builds `kupcad` (`core/zig-out/bin/kupcad`) and the extension, then opens a VS Code window on
`examples/` with this extension in it, in place of an installed one. It needs the `code`
command: in VS Code, `Shell Command: Install 'code' command in PATH`.

Or open the repository in VS Code and press F5 (`Run and Debug`, `KupCAD extension`, from
`.vscode/launch.json`): the same build, then an Extension Development Host on `examples/`, with
the debugger on the host's code. Either way the extension runs in development, so it takes the
checkout's `kupcad`, not a release (a `kupcad.serverPath` you set still comes first). Open a
`.kup` file, then `KupCAD: Open Viewer`.

While you work on it:

```sh
pnpm --filter kupcad-vscode watch     # the host and the page, rebuilt as they change
pnpm --filter kupcad-vscode test      # the host's tests in Node, the page's under jsdom
pnpm --filter kupcad-vscode test:integration  # built, on core's kupcad: its debug adapter, then a real VS Code
pnpm --filter kupcad-vscode check     # svelte-check over both
pnpm --filter kupcad-vscode build     # dist/extension.cjs and dist-webview/, once
```

With `watch` running, a change to the host needs the window reloaded (`Developer: Reload
Window`), one to the page (`src/webview/`, or `@kupcad/ui`, which it bundles) `Developer: Reload
Webviews`. A change to the core needs `pnpm build:core:native`, then
the window reloaded, which starts the language server again. The webview's own developer tools
are `Developer: Open Webview Developer Tools`; the host logs to the `KupCAD` output.

The host's tests run against a stand-in for VS Code's API (`src/extension/testing/vscode.js`,
which Vitest gives the code as `vscode`); the page's, its bridge to the host, under jsdom.
`test:integration` first speaks to `kupcad dap` with VS Code's own test client of debug adapters
(`test/debug-adapter.js`), then runs the built extension in a real VS Code, the newest stable (downloaded into
`.vscode-test/` the first time), on the `kupcad` in `core/zig-out` (or the one `KUPCAD` names;
build it with `zig build` in `core/`): `test/run.js` starts VS Code on a copy of
`test/workspace/`, which runs `test/suite.cjs` in its extension host. It checks a script's
diagnostics, formatting and hover, that the viewer opens, and a debug session: a breakpoint, a
step, the end; on Linux it needs a display
(`xvfb-run -a`, as CI runs it).
