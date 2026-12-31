"""Holds Locus's speed and memory beside OpenCascade's on the same shapes (Leo, 2026-12-30:
no slower, and no more memory). Each case is made at a size and at four times that size by
both kernels, each run in a process of its own: a KupCAD script by the CLI, and the same
shape through the OCP bindings with its validity check and volume (a sketch's area), which
Locus's results always have. A case with `writes` is written to a file by both in place of
that. What starting up takes is taken off both.

A case fails when, at its larger size,
- the volumes or areas differ,
- Locus takes more than `time` times OpenCascade's time,
- Locus's peak memory is more than `memory` times OpenCascade's,
or when Locus's time from the first size to the second grows more than `growth` times.
Seconds alone fail nothing: a shared runner's speed says little, so both kernels run in turn
on one machine, the best of three runs kept. A case Locus is known to lose has a limit over
1 and says why (`known`); the limit comes down with the fix.

    pnpm check:locus-speed [path of a ReleaseSafe kupcad] [part of a case's name]

builds the CLI in ReleaseSafe, as the releases are, unless given one. Needs the bindings
(`pip install -r core/scripts/requirements.txt`).
"""

import math
import os
import pathlib
import subprocess
import sys
import tempfile
import threading
import time

CORE = pathlib.Path(__file__).resolve().parent.parent
RUNS = 3
# Seconds one run may take
LIMIT = 120
# Below this many seconds a time is the machine's noise: read as this long
LEAST_TIME = 0.02
# Below this many megabytes a peak is the allocator's steps: read as this much
LEAST_MEMORY = 10
VOLUME = 1e-9
# OpenCascade's mesh: how far a chord may lie off its curve, and how far it may turn, about as
# fine as a script's circles are cut
SAG = 0.05
TURN = 0.2
# How many times "moved copies" moves its plate
COPIES = 20
# What the line of OpenCascade's results starts with
MEASURED = "measured"
# ru_maxrss is bytes on macOS, kilobytes on Linux
RSS_UNIT = 1e6 if sys.platform == "darwin" else 1e3

TEETH = "an offset is an overlay of a region for each side and corner, not of one moved outline"
STAR = "a prism of many sides grows faster than its sides (not traced yet)"


def grid(n):
    side = round(n**0.5)
    return [(i * 5, j * 5) for i in range(side) for j in range(side)]


def star(n):
    points = []
    for i in range(n):
        r, a = (20 if i % 2 else 14), 2 * math.pi * i / n
        points.append((round(r * math.cos(a), 6), round(r * math.sin(a), 6)))
    return points


def wave(n):
    points = []
    for i in range(n):
        a = 2 * math.pi * i / n
        r = 20 + 1.5 * math.sin(9 * a)
        points.append((round(r * math.cos(a), 6), round(r * math.sin(a), 6)))
    return points


def ground(n):
    """A square of heights closed to a solid: its points and its triangles."""
    side = round(n**0.5)
    across = [(i, j) for i in range(side + 1) for j in range(side + 1)]
    points = [(i, j, round(5 + math.sin(i * 0.7) * math.cos(j * 0.9), 6)) for i, j in across]
    points += [(i, j, 0) for i, j in across]
    under = len(across)

    def at(i, j):
        return i * (side + 1) + j

    faces, rim = [], []
    for i in range(side):
        for j in range(side):
            a, b, c, d = at(i, j), at(i + 1, j), at(i + 1, j + 1), at(i, j + 1)
            faces += [(a, b, c), (a, c, d)]
            faces += [(under + a, under + c, under + b), (under + a, under + d, under + c)]
        rim += [(at(i, 0), at(i + 1, 0)), (at(i + 1, side), at(i, side))]
        rim += [(at(side, i), at(side, i + 1)), (at(0, i + 1), at(0, i))]
    for a, b in rim:
        faces += [(b, a, under + a), (b, under + a, under + b)]
    return points, faces


def grooves(n):
    side = [(10 + 2 * (i % 2), i * 0.5) for i in range(n)]
    return [(0, 0), *side, (0, (n - 1) * 0.5)]


def listed(points):
    return "[" + ",".join("[" + ",".join(map(repr, p)) + "]" for p in points) + "]"


def boxes(n, size, z):
    return f"{listed(grid(n))}.map {{ |p| cube({size}).translate(p[0] + 1, p[1] + 1, {z}) }}"


def plate(n):
    side = round(n**0.5) * 5
    return f"cube([{side}, {side}, 5])"


def drilled(n):
    return f"{plate(n)} - union({boxes(n, '[3, 3, 7]', -1)})"


def holed(n, hole):
    side = round(n**0.5) * 5
    return (
        f"b = square([{side}, {side}])\n"
        f"{listed(grid(n))}.each {{ |p| b = b - {hole} }}\nputs b.area"
    )


def comb(n, box, move):
    return f"union((0...{n}).map {{ |i| cube({box}).translate({move}) }})"


# Each case: its two sizes, its limits and its script. The shape of the same name in `occt`
# is the same shape.
CASES = {
    "square holes": {
        "sizes": (400, 1600),
        "time": 1.0,
        "memory": 1.0,
        "growth": 8,
        "script": lambda n: f"puts ({plate(n)} - union({boxes(n, '[3, 3, 7]', -1)})).volume",
    },
    "pegs on a plate": {
        "sizes": (400, 1600),
        "time": 1.0,
        "memory": 1.0,
        "growth": 8,
        "script": lambda n: f"puts union([{plate(n)}] + {boxes(n, '[3, 3, 7]', 2)}).volume",
    },
    "boxes apart": {
        "sizes": (400, 1600),
        "time": 1.0,
        "memory": 1.0,
        "growth": 8,
        "script": lambda n: f"puts union({boxes(n, '[3, 3, 3]', 0)}).volume",
    },
    "chain of turned boxes": {
        "sizes": (400, 1600),
        "time": 1.0,
        "memory": 1.0,
        "growth": 8,
        "script": lambda n: (
            f"puts union((0...{n}).map {{ |i| cube(5).rotate(0, 0, 10 + i % 7)"
            ".translate(i * 4, 0, (i % 3) * 0.7) }).volume"
        ),
    },
    "holes one by one": {
        "sizes": (25, 100),
        "time": 1.0,
        "memory": 1.0,
        "growth": 20,
        "script": lambda n: (
            f"b = {plate(n)}\n{boxes(n, '[3, 3, 7]', -1)}.each {{ |h| b = b - h }}\nputs b.volume"
        ),
    },
    "star prism": {
        "sizes": (1600, 6400),
        "time": 1.0,
        "memory": 1.0,
        "growth": 14,
        "known": STAR,
        "script": lambda n: f"puts polygon({listed(star(n))}).extrude(5).volume",
    },
    "star less a box": {
        "sizes": (1600, 6400),
        "time": 1.0,
        "memory": 1.0,
        "growth": 14,
        "known": STAR,
        "script": lambda n: (
            f"puts (polygon({listed(star(n))}).extrude(5)"
            " - cube([50, 50, 5]).translate(0.123, 0.217, 2)).volume"
        ),
    },
    "grooved shaft": {
        "sizes": (1600, 6400),
        "time": 1.0,
        "memory": 1.0,
        "growth": 8,
        "script": lambda n: f"puts polygon({listed(grooves(n))}).revolve.volume",
    },
    "moved copies": {
        "sizes": (100, 400),
        "time": 1.0,
        "memory": 1.0,
        "growth": 8,
        "script": lambda n: (
            f"b = {drilled(n)}\ns = 0\n"
            f"(0...{COPIES}).each {{ |i| s = s + b.rotate(10, 20, i).translate(i, 0, 0).volume }}\n"
            "puts s"
        ),
    },
    "drilled plate as STEP": {
        "sizes": (400, 1600),
        "time": 1.0,
        "memory": 1.0,
        "growth": 8,
        "writes": ".step",
        "script": lambda n: f"b = {drilled(n)}\nb",
    },
    "drilled plate as STL": {
        "sizes": (400, 1600),
        "time": 1.0,
        "memory": 1.0,
        "growth": 8,
        "writes": ".stl",
        "script": lambda n: f"b = {drilled(n)}\nb",
    },
    "grooved shaft as STL": {
        "sizes": (400, 1600),
        "time": 1.0,
        "memory": 1.0,
        "growth": 8,
        "writes": ".stl",
        "script": lambda n: f"b = polygon({listed(grooves(n))}).revolve\nb",
    },
    "slice of a plate": {
        "sizes": (400, 1600),
        "time": 1.0,
        "memory": 1.0,
        "growth": 8,
        "script": lambda n: f"b = {drilled(n)}\nputs b.slice(2).area",
    },
    "crossed combs": {
        # Twice the bars, four times the crossings
        "sizes": (20, 40),
        "time": 1.0,
        "memory": 1.0,
        "growth": 8,
        "script": lambda n: (
            f"puts ({comb(n, f'[1, {2 * n}, 3]', 'i * 2, 0, 0')}"
            f" & {comb(n, f'[{2 * n}, 1, 3]', '0, i * 2, 1')}).volume"
        ),
    },
    "ground of triangles": {
        "sizes": (1600, 6400),
        "time": 1.0,
        "memory": 1.0,
        "growth": 10,
        "script": lambda n: f"puts polyhedron({', '.join(map(listed, ground(n)))}).volume",
    },
    "sketch with square holes": {
        "sizes": (400, 1600),
        "time": 1.0,
        "memory": 1.0,
        "growth": 10,
        "script": lambda n: holed(n, "square(3).translate(p[0] + 1, p[1] + 1)"),
    },
    "sketch with round holes": {
        "sizes": (400, 1600),
        "time": 1.0,
        "memory": 1.0,
        "growth": 10,
        "script": lambda n: holed(n, "circle(r: 1.5).translate(p[0] + 2.5, p[1] + 2.5)"),
    },
    "crossing discs": {
        "sizes": (400, 1600),
        "time": 1.0,
        "memory": 1.0,
        "growth": 10,
        "script": lambda n: (
            f"b = circle(r: 3)\n{listed(grid(n))}.each"
            " { |p| b = b + circle(r: 3).translate(p[0], p[1]) }\nputs b.area"
        ),
    },
    "wave grown": {
        "sizes": (1600, 6400),
        "time": 1.0,
        "memory": 1.0,
        "growth": 10,
        # Two sides that part by less than the tolerance beside a shallow inward corner are
        # one there: the outline may lie off by the tolerance (1e-5) along its length (135)
        "volume": 1e-6,
        "script": lambda n: f"puts polygon({listed(wave(n))}).offset(1).area",
    },
    "star shrunk": {
        "sizes": (400, 1600),
        "time": 1.0,
        "memory": 1.5,
        "growth": 10,
        "known": TEETH,
        "script": lambda n: f"puts polygon({listed(star(n))}).offset(-0.5).area",
    },
}


def occt(name, n, path):
    """Makes the case's shape with OpenCascade, written to `path` when the case writes one;
    prints its volume or area, seconds and megabytes."""
    import resource

    from OCP.BRepAlgoAPI import BRepAlgoAPI_Common, BRepAlgoAPI_Cut, BRepAlgoAPI_Fuse
    from OCP.BRepBuilderAPI import (
        BRepBuilderAPI_MakeEdge,
        BRepBuilderAPI_MakeFace,
        BRepBuilderAPI_MakePolygon,
        BRepBuilderAPI_MakeSolid,
        BRepBuilderAPI_MakeWire,
        BRepBuilderAPI_Sewing,
        BRepBuilderAPI_Transform,
    )
    from OCP.BRepCheck import BRepCheck_Analyzer
    from OCP.BRepGProp import BRepGProp
    from OCP.BRepMesh import BRepMesh_IncrementalMesh
    from OCP.BRepOffsetAPI import BRepOffsetAPI_MakeOffset
    from OCP.BRepPrimAPI import (
        BRepPrimAPI_MakeBox,
        BRepPrimAPI_MakePrism,
        BRepPrimAPI_MakeRevol,
    )
    from OCP.collections import List_TopoDS_Shape
    from OCP.GeomAbs import GeomAbs_JoinType
    from OCP.gp import gp_Ax1, gp_Ax2, gp_Circ, gp_Dir, gp_Pln, gp_Pnt, gp_Trsf, gp_Vec
    from OCP.GProp import GProp_GProps
    from OCP.STEPControl import STEPControl_StepModelType, STEPControl_Writer
    from OCP.StlAPI import StlAPI_Writer
    from OCP.TopAbs import TopAbs_WIRE
    from OCP.TopExp import TopExp_Explorer
    from OCP.TopoDS import TopoDS

    axis = gp_Ax1(gp_Pnt(0, 0, 0), gp_Dir(0, 0, 1))

    def peak():
        return resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / RSS_UNIT

    def box(x, y, z, a, b, c):
        return BRepPrimAPI_MakeBox(gp_Pnt(x, y, z), a, b, c).Shape()

    def small(size, z):
        return [box(x + 1, y + 1, z, *size) for x, y in grid(n)]

    def run(operation, first, rest):
        arguments, tools = List_TopoDS_Shape(), List_TopoDS_Shape()
        arguments.Append(first)
        for shape in rest:
            tools.Append(shape)
        made = operation()
        made.SetArguments(arguments)
        made.SetTools(tools)
        made.Build()
        return made.Shape()

    def face(points):
        wire = BRepBuilderAPI_MakePolygon()
        for point in points:
            wire.Add(gp_Pnt(*point))
        wire.Close()
        return BRepBuilderAPI_MakeFace(wire.Wire()).Face()

    def prism():
        outline = face([(x, y, 0) for x, y in star(n)])
        return BRepPrimAPI_MakePrism(outline, gp_Vec(0, 0, 5)).Shape()

    def turned(i):
        turn, move = gp_Trsf(), gp_Trsf()
        turn.SetRotation(axis, math.radians(10 + i % 7))
        move.SetTranslation(gp_Vec(i * 4, 0, (i % 3) * 0.7))
        move.Multiply(turn)
        return BRepBuilderAPI_Transform(box(0, 0, 0, 5, 5, 5), move, True).Shape()

    def drilled():
        return run(BRepAlgoAPI_Cut, box(0, 0, 0, side, side, 5), small((3, 3, 7), -1))

    def square(x, y, a):
        return face([(x, y, 0), (x + a, y, 0), (x + a, y + a, 0), (x, y + a, 0)])

    def disc(x, y, r):
        circle = gp_Circ(gp_Ax2(gp_Pnt(x, y, 0), gp_Dir(0, 0, 1)), r)
        edge = BRepBuilderAPI_MakeEdge(circle).Edge()
        return BRepBuilderAPI_MakeFace(BRepBuilderAPI_MakeWire(edge).Wire()).Face()

    def grown(points, by):
        made = BRepOffsetAPI_MakeOffset(
            face([(x, y, 0) for x, y in points]), GeomAbs_JoinType.GeomAbs_Arc
        )
        made.Perform(by)
        wires = TopExp_Explorer(made.Shape(), TopAbs_WIRE)
        return BRepBuilderAPI_MakeFace(TopoDS.Wire(wires.Current())).Face()

    def moved(shape, i):
        # As a script turns: about x, then y, then z
        whole = gp_Trsf()
        for along, degrees in (((1, 0, 0), 10), ((0, 1, 0), 20), ((0, 0, 1), i)):
            turn = gp_Trsf()
            turn.SetRotation(gp_Ax1(gp_Pnt(0, 0, 0), gp_Dir(*along)), math.radians(degrees))
            whole.PreMultiply(turn)
        move = gp_Trsf()
        move.SetTranslation(gp_Vec(i, 0, 0))
        whole.PreMultiply(move)
        return BRepBuilderAPI_Transform(shape, whole, True).Shape()

    def measured(shape):
        if not BRepCheck_Analyzer(shape).IsValid():
            raise SystemExit("OpenCascade's shape is not valid")
        properties = GProp_GProps()
        of = BRepGProp.SurfaceProperties_s if flat else BRepGProp.VolumeProperties_s
        of(shape, properties)
        return properties.Mass()

    flat, copies = False, ()
    before, start = peak(), time.perf_counter()
    side = round(n**0.5) * 5
    if name == "square holes":
        shape = drilled()
    elif name == "pegs on a plate":
        shape = run(BRepAlgoAPI_Fuse, box(0, 0, 0, side, side, 5), small((3, 3, 7), 2))
    elif name == "boxes apart":
        first, *rest = small((3, 3, 3), 0)
        shape = run(BRepAlgoAPI_Fuse, first, rest)
    elif name == "chain of turned boxes":
        first, *rest = [turned(i) for i in range(n)]
        shape = run(BRepAlgoAPI_Fuse, first, rest)
    elif name == "holes one by one":
        shape = box(0, 0, 0, side, side, 5)
        for hole in small((3, 3, 7), -1):
            shape = run(BRepAlgoAPI_Cut, shape, [hole])
    elif name == "star prism":
        shape = prism()
    elif name == "star less a box":
        shape = run(BRepAlgoAPI_Cut, prism(), [box(0.123, 0.217, 2, 50, 50, 5)])
    elif name in ("grooved shaft", "grooved shaft as STL"):
        outline = face([(x, 0, z) for x, z in grooves(n)])
        shape = BRepPrimAPI_MakeRevol(outline, axis).Shape()
    elif name == "moved copies":
        shape = drilled()
        copies = range(COPIES)
    elif name in ("drilled plate as STEP", "drilled plate as STL"):
        shape = drilled()
    elif name == "slice of a plate":
        plane = gp_Pln(gp_Pnt(0, 0, 2), gp_Dir(0, 0, 1))
        cut = BRepBuilderAPI_MakeFace(plane, -1, side + 1, -1, side + 1).Face()
        shape, flat = run(BRepAlgoAPI_Common, drilled(), [cut]), True
    elif name == "crossed combs":
        along = [box(i * 2, 0, 0, 1, 2 * n, 3) for i in range(n)]
        across = [box(0, i * 2, 1, 2 * n, 1, 3) for i in range(n)]
        first, second = (run(BRepAlgoAPI_Fuse, bars[0], bars[1:]) for bars in (along, across))
        shape = run(BRepAlgoAPI_Common, first, [second])
    elif name == "ground of triangles":
        points, faces = ground(n)
        sewing = BRepBuilderAPI_Sewing(1e-6)
        for corners in faces:
            sewing.Add(face([points[i] for i in corners]))
        sewing.Perform()
        shape = BRepBuilderAPI_MakeSolid(TopoDS.Shell(sewing.SewedShape())).Solid()
    elif name == "sketch with square holes":
        holes = [square(x + 1, y + 1, 3) for x, y in grid(n)]
        shape, flat = run(BRepAlgoAPI_Cut, square(0, 0, side), holes), True
    elif name == "sketch with round holes":
        holes = [disc(x + 2.5, y + 2.5, 1.5) for x, y in grid(n)]
        shape, flat = run(BRepAlgoAPI_Cut, square(0, 0, side), holes), True
    elif name == "crossing discs":
        first, *rest = [disc(x, y, 3) for x, y in grid(n)]
        shape, flat = run(BRepAlgoAPI_Fuse, first, rest), True
    elif name == "wave grown":
        shape, flat = grown(wave(n), 1), True
    elif name == "star shrunk":
        shape, flat = grown(star(n), -0.5), True
    else:
        raise SystemExit(f"no such case: {name}")
    if path and path.endswith(".stl"):
        BRepMesh_IncrementalMesh(shape, SAG, False, TURN)
        writer = StlAPI_Writer()
        writer.ASCIIMode = False
        writer.Write(shape, path)
        result = 0
    elif path:
        writer = STEPControl_Writer()
        writer.Transfer(shape, STEPControl_StepModelType.STEPControl_AsIs)
        writer.Write(path)
        result = 0
    else:
        result = sum(measured(moved(shape, i)) for i in copies) if copies else measured(shape)
    # Its STEP writer prints lines of its own round this one
    print(f"\n{MEASURED}", result, time.perf_counter() - start, peak() - before)


def timed(command):
    """Runs a command: its output, seconds and peak megabytes; raises on a failure."""
    start = time.perf_counter()
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    late = threading.Event()
    timer = threading.Timer(LIMIT, lambda: (late.set(), process.kill()))
    timer.start()
    output = process.stdout.read().strip()
    # wait4 and not wait: it gives this child's own peak
    _, status, usage = os.wait4(process.pid, 0)
    timer.cancel()
    process.returncode = os.waitstatus_to_exitcode(status)
    if late.is_set():
        raise RuntimeError(f"over {LIMIT} s")
    if process.returncode != 0:
        raise RuntimeError(output[-400:] or f"exit {process.returncode}")
    return output, time.perf_counter() - start, usage.ru_maxrss / RSS_UNIT


def measure(kupcad, script, name, n, empty):
    """Both kernels in turn, `RUNS` times: (volume, best seconds, best megabytes) of each; the
    volume of a case that writes a file is 0."""
    ending = CASES[name].get("writes")
    files = [f"{script}-{kernel}{ending}" for kernel in ("locus", "occt")] if ending else ()
    mine = ["build", script, "-o", files[0]] if ending else ["run", script]
    ours, theirs = [], []
    for _ in range(RUNS):
        output, seconds, memory = timed([kupcad, *mine])
        ours.append((0.0 if ending else float(output), seconds - empty[0], memory - empty[1]))
        output, _, _ = timed([sys.executable, __file__, "--occt", name, str(n), *files[1:]])
        line = next(x for x in output.splitlines() if x.startswith(MEASURED))
        theirs.append(tuple(map(float, line.split()[1:])))
        for path in map(pathlib.Path, files):
            if not path.stat().st_size:
                raise RuntimeError(f"{path.name} is empty")
            path.unlink()
    return [(r[0][0], min(x[1] for x in r), min(x[2] for x in r)) for r in (ours, theirs)]


def judge(name, case, results):
    """What of the case's limits is broken, and the line that tells it."""
    small, large = results
    (_, seconds, memory), (_, their_seconds, their_memory) = large
    ratio = max(seconds, LEAST_TIME) / max(their_seconds, LEAST_TIME)
    share = max(memory, LEAST_MEMORY) / max(their_memory, LEAST_MEMORY)
    growth = max(seconds, LEAST_TIME) / max(small[0][1], LEAST_TIME)
    broken = []
    for (mine, *_), (other, *_) in results:
        if not abs(mine - other) <= case.get("volume", VOLUME) * abs(other):
            broken.append(f"volume {mine!r}, OpenCascade's {other!r}")
    if ratio > case["time"]:
        broken.append(f"{ratio:.2f} times OpenCascade's time, limit {case['time']}")
    if share > case["memory"]:
        broken.append(f"{share:.2f} times OpenCascade's memory, limit {case['memory']}")
    if growth > case["growth"]:
        broken.append(f"{growth:.1f} times the time at four times the size, limit {case['growth']}")
    line = (
        f"{name:24} {case['sizes'][1]:5}  {seconds:7.2f} s {their_seconds:7.2f} s {ratio:6.2f}x"
        f"  {memory:5.0f} MB {their_memory:5.0f} MB {share:5.2f}x  growth {growth:5.1f}"
    )
    return broken, line


def built():
    """The CLI in ReleaseSafe, built where `zig build` puts it."""
    subprocess.run(["zig", "build", "-Doptimize=safe"], cwd=CORE, check=True)
    return str(CORE / "zig-out" / "bin" / "kupcad")


def main(arguments):
    kupcad = str(pathlib.Path(arguments[0]).resolve()) if arguments else built()
    wanted = arguments[1] if len(arguments) > 1 else ""
    failed = 0
    with tempfile.TemporaryDirectory() as folder:
        script = pathlib.Path(folder) / "case.kup"

        def write(text):
            script.write_text(f"CAD.config(engine: :brep)\n{text}\n")

        write("puts 1")
        starts = [timed([kupcad, "run", str(script)]) for _ in range(5)]
        empty = (min(s[1] for s in starts), min(s[2] for s in starts))
        print("case, larger size: time of Locus, of OpenCascade, ratio; peak memory likewise")
        for name, case in CASES.items():
            if wanted not in name:
                continue
            try:
                results = []
                for n in case["sizes"]:
                    write(case["script"](n))
                    results.append(measure(kupcad, str(script), name, n, empty))
            except (RuntimeError, ValueError) as error:
                failed += 1
                print(f"{name:24} FAILED: {error}", flush=True)
                continue
            broken, line = judge(name, case, results)
            failed += bool(broken)
            note = f"  known: {case['known']}" if "known" in case and not broken else ""
            print(line + note, flush=True)
            for reason in broken:
                print(f"{'':24} FAILED: {reason}", flush=True)
    print(f"{failed} failed" if failed else "every case within its limits")
    return 1 if failed else 0


if __name__ == "__main__":
    if sys.argv[1:2] == ["--occt"]:
        occt(sys.argv[2], int(sys.argv[3]), "".join(sys.argv[4:5]))
    else:
        raise SystemExit(main(sys.argv[1:]))
