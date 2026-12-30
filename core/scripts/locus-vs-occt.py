"""Holds Locus's speed and memory beside OpenCascade's on the same shapes (Leo, 2026-12-30:
no slower, and no more memory). Each case is made at a size and at four times that size by
both kernels, each run in a process of its own: a KupCAD script by the CLI, and the same
shape through the OCP bindings with its validity check and volume, which Locus's results
always have. What starting up takes is taken off both.

A case fails when, at its larger size,
- the volumes differ,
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
# ru_maxrss is bytes on macOS, kilobytes on Linux
RSS_UNIT = 1e6 if sys.platform == "darwin" else 1e3

STAR = "a prism of many sides grows faster than its sides (not traced yet)"
FOLD = "a list of solids is joined one at a time (pipeline.chain)"


def grid(n):
    side = round(n**0.5)
    return [(i * 5, j * 5) for i in range(side) for j in range(side)]


def star(n):
    points = []
    for i in range(n):
        r, a = (20 if i % 2 else 14), 2 * math.pi * i / n
        points.append((round(r * math.cos(a), 6), round(r * math.sin(a), 6)))
    return points


def grooves(n):
    side = [(10 + 2 * (i % 2), i * 0.5) for i in range(n)]
    return [(0, 0), *side, (0, (n - 1) * 0.5)]


def listed(points):
    return "[" + ",".join(f"[{a!r},{b!r}]" for a, b in points) + "]"


def boxes(n, size, z):
    return f"{listed(grid(n))}.map {{ |p| cube({size}).translate(p[0] + 1, p[1] + 1, {z}) }}"


def plate(n):
    side = round(n**0.5) * 5
    return f"cube([{side}, {side}, 5])"


# Each case: its two sizes, its limits and its script. The shape of the same name in `occt`
# is the same shape.
CASES = {
    "square holes": {
        "sizes": (100, 400),
        "time": 6.0,
        "memory": 1.0,
        "growth": 25,
        "known": FOLD,
        "script": lambda n: f"puts ({plate(n)} - union({boxes(n, '[3, 3, 7]', -1)})).volume",
    },
    "pegs on a plate": {
        "sizes": (100, 400),
        "time": 16.0,
        "memory": 1.0,
        "growth": 25,
        "known": FOLD,
        "script": lambda n: f"puts union([{plate(n)}] + {boxes(n, '[3, 3, 7]', 2)}).volume",
    },
    "boxes apart": {
        "sizes": (100, 400),
        "time": 42.0,
        "memory": 1.0,
        "growth": 27,
        "known": FOLD,
        "script": lambda n: f"puts union({boxes(n, '[3, 3, 3]', 0)}).volume",
    },
    "chain of turned boxes": {
        "sizes": (100, 400),
        "time": 21.0,
        "memory": 1.0,
        "growth": 24,
        "known": FOLD,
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
}


def occt(name, n):
    """Makes the case's shape with OpenCascade; prints its volume, seconds and megabytes."""
    import resource

    from OCP.BRepAlgoAPI import BRepAlgoAPI_Cut, BRepAlgoAPI_Fuse
    from OCP.BRepBuilderAPI import (
        BRepBuilderAPI_MakeFace,
        BRepBuilderAPI_MakePolygon,
        BRepBuilderAPI_Transform,
    )
    from OCP.BRepCheck import BRepCheck_Analyzer
    from OCP.BRepGProp import BRepGProp
    from OCP.BRepPrimAPI import (
        BRepPrimAPI_MakeBox,
        BRepPrimAPI_MakePrism,
        BRepPrimAPI_MakeRevol,
    )
    from OCP.collections import List_TopoDS_Shape
    from OCP.gp import gp_Ax1, gp_Dir, gp_Pnt, gp_Trsf, gp_Vec
    from OCP.GProp import GProp_GProps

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

    before, start = peak(), time.perf_counter()
    side = round(n**0.5) * 5
    if name == "square holes":
        shape = run(BRepAlgoAPI_Cut, box(0, 0, 0, side, side, 5), small((3, 3, 7), -1))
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
    elif name == "grooved shaft":
        outline = face([(x, 0, z) for x, z in grooves(n)])
        shape = BRepPrimAPI_MakeRevol(outline, axis).Shape()
    else:
        raise SystemExit(f"no such case: {name}")
    if not BRepCheck_Analyzer(shape).IsValid():
        raise SystemExit("OpenCascade's shape is not valid")
    properties = GProp_GProps()
    BRepGProp.VolumeProperties_s(shape, properties)
    print(properties.Mass(), time.perf_counter() - start, peak() - before)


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
    """Both kernels in turn, `RUNS` times: (volume, best seconds, best megabytes) of each."""
    ours, theirs = [], []
    for _ in range(RUNS):
        output, seconds, memory = timed([kupcad, "run", script])
        ours.append((float(output), seconds - empty[0], memory - empty[1]))
        output, _, _ = timed([sys.executable, __file__, "--occt", name, str(n)])
        theirs.append(tuple(map(float, output.split())))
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
        if not abs(mine - other) <= VOLUME * abs(other):
            broken.append(f"volume {mine!r}, OpenCascade's {other!r}")
    if ratio > case["time"]:
        broken.append(f"{ratio:.2f} times OpenCascade's time, limit {case['time']}")
    if share > case["memory"]:
        broken.append(f"{share:.2f} times OpenCascade's memory, limit {case['memory']}")
    if growth > case["growth"]:
        broken.append(f"{growth:.1f} times the time at four times the size, limit {case['growth']}")
    line = (
        f"{name:22} {case['sizes'][1]:5}  {seconds:7.2f} s {their_seconds:7.2f} s {ratio:6.2f}x"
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
                print(f"{name:22} FAILED: {error}", flush=True)
                continue
            broken, line = judge(name, case, results)
            failed += bool(broken)
            note = f"  known: {case['known']}" if "known" in case and not broken else ""
            print(line + note, flush=True)
            for reason in broken:
                print(f"{'':22} FAILED: {reason}", flush=True)
    print(f"{failed} failed" if failed else "every case within its limits")
    return 1 if failed else 0


if __name__ == "__main__":
    if sys.argv[1:2] == ["--occt"]:
        occt(sys.argv[2], int(sys.argv[3]))
    else:
        raise SystemExit(main(sys.argv[1:]))
