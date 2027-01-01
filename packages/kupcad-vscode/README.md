# KupCAD for VS Code

Write parametric 3D models as code, and see them as you type.

[KupCAD](https://kupcad.org) is a small, Ruby-like language for CAD: a script describes a part,
its sizes are parameters, and it exports to STL, 3MF, STEP and more. This extension adds the
editor support and a 3D viewer beside your script.

```kupcad
width = param(:width, default: 40, validate: { min: 20, max: 120 })

plate = cube(x: width, y: 30, z: 4, round_r: 3)
hole = cylinder(d: 4, h: 10).translate(x: 8, y: 15, z: -1)
plate.difference([hole, hole.translate(x: width - 16)])
```

## Getting started

1. Install the extension.
2. Open or create a `.kup` file.
3. Click the viewer button in the editor's title bar, or run **KupCAD: Open Viewer** from the
   command palette.

That's all. The first time, the extension downloads the `kupcad` command-line tool it needs and
keeps it up to date. If you already have `kupcad` installed, it uses yours.

## What you get

### In the editor

- Syntax highlighting.
- Errors and warnings as you type, with quick fixes where there is one.
- Hover over a function to see its documentation and an example.
- Go to definition, outline, inlay hints and formatting (Format Document).

### The viewer

The viewer shows the model of the script you're editing, and rebuilds it every time you change
the script or a file it imports.

- **Look around** the way you would in a slicer: drag with the left button to turn, with the
  middle or right button to pan, and scroll to zoom.
- **Keys:** `0` to `6` for the iso, top, bottom, front, back, left and right views, `F` to fit
  the model, `I` and `O` to zoom in and out.
- **Show it how you need it:** solid, x-ray or wireframe; edges; axes; a grid or the build plate;
  a section through the model (scroll with Option to move it).
- **Parts:** each part with its colour, listed beside the model. Click one to select it.
- **Screenshot** button for a picture of the view.
- **Messages:** what the script printed, its warnings and its errors, under the model. Click
  one to jump to its line.

Your layout and view settings are remembered between sessions.

### Parameters

A script's `param(...)` values appear as sliders and fields beside the model. Change one and the
model rebuilds with it. A value outside the parameter's range is refused and marked.

### Presets

Save a set of parameter values under a name with **Save as preset…**, and pick it again from the
list above the parameters. Presets live in a file next to your script (`bracket.kup` keeps them
in `bracket.presets.json`), so you can commit and share them.

### Export

Run **KupCAD: Export…** (also in the editor's title bar and the viewer's toolbar), pick a
format and a place, and the model is built with the values you set in the viewer.

| Format | Use it for |
|---|---|
| STL, 3MF | 3D printing (3MF keeps parts and colours) |
| STEP | other CAD programs |
| GLB, glTF, OBJ | 3D viewers and the web |
| SVG, DXF | laser cutting and 2D drawings |

### Debugger

Click beside a line number to set a breakpoint, and press F5: the script stops there. See its
variables, go on line by line (F10 over a call, F11 into it), and evaluate what you type in the
Debug Console. It also stops at an error nothing rescues.

F5 debugs the script in the editor with the values set in the viewer. A `launch.json` can name
another script and its values (`program` and `params`); the
[documentation](https://docs.kupcad.org/reference/tooling/debugger/) has them.

### Tests

KupCAD scripts can have `test("name") do ... end` blocks. A **Run test** button appears above
each, and **Run all tests** above the first. The results show in a terminal.

## Settings

You don't need to change any of these.

| Setting | Default | What it does |
|---|---|---|
| `kupcad.serverPath` | empty | Use a specific `kupcad` instead of the one the extension manages. |
| `kupcad.binary.autoUpdate` | on | Install new versions of `kupcad` automatically. Off: ask first. |
| `kupcad.binary.channel` | `stable` | `prerelease` to try release candidates. |
| `kupcad.memoryLimit` | 8 | Most memory, in GB, a script may use. Raise it for very large models. |
| `kupcad.viewport.port` | 9001 | Port the viewer connects on. Change it only if 9001 is busy. |

These are machine settings: a project you open can't change them for you.

**KupCAD: Update CLI** checks for a newer `kupcad` right away.

## Safe to open others' scripts

- Opening a script never writes files: the preview runs with no access to your disk for writing.
- A script you debug runs as `kupcad run` runs it, and may write files: it starts only when you
  start it, and never in a folder you haven't trusted. A project's `launch.json` can name a
  script and its values, not a program to run.
- A script can't use more memory than `kupcad.memoryLimit`.
- The `kupcad` the extension downloads is checked against the release's checksums and its signed
  build provenance before it is installed.
- The viewer talks only to your own machine.

The details are in [DEVELOPMENT.md](DEVELOPMENT.md#security-in-detail).

## Known issues

- Exact STEP geometry (`CAD.config(engine: :brep)`) is still in progress, and the viewer can't
  show a model built that way yet. It says so.

## Learn more

- [Documentation](https://docs.kupcad.org): guides, examples and the full reference.
- [Playground](https://kupcad.org/playground/): try KupCAD in your browser.
- [Report a problem or suggest something](https://github.com/kupcad/kupcad/issues).
- Working on the extension itself? See [DEVELOPMENT.md](DEVELOPMENT.md).
