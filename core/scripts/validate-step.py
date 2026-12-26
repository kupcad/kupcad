"""Builds a model of every kind the B-Rep engine exports (a box, a cylinder, a sphere, a
cone, an extrusion with a hole, a revolution with an apex, a turned copy, and boolean
results: a corner union, a box with a void, two solids touching along an edge, a cut by a
slanted plane) with the kupcad binary, and reads each STEP file back with OpenCascade
through the OCP bindings. A file its reader had anything to say about while loading (its
check list), one that does not transfer to a shape, a shape its checker finds invalid, a
face or solid count other than Locus's, a volume off the exact one, or a header whose counts
(the writer's report, in FILE_DESCRIPTION) differ from what OpenCascade finds fails. Run `pnpm check:step` from the
repository root after `zig build`, with the bindings installed (`pip install -r
core/scripts/requirements.txt`).
"""

import math
import pathlib
import re
import subprocess
import sys
import tempfile

from OCP.Bnd import Bnd_Box
from OCP.BRepAdaptor import BRepAdaptor_Surface
from OCP.BRepBndLib import BRepBndLib
from OCP.BRepCheck import BRepCheck_Analyzer
from OCP.BRepGProp import BRepGProp
from OCP.BRepMesh import BRepMesh_IncrementalMesh
from OCP.GeomAbs import GeomAbs_Plane
from OCP.GProp import GProp_GProps
from OCP.IFSelect import IFSelect_RetDone
from OCP.Precision import Precision
from OCP.STEPControl import STEPControl_Reader
from OCP.TopAbs import TopAbs_FACE, TopAbs_SOLID
from OCP.TopExp import TopExp_Explorer
from OCP.TopoDS import TopoDS

KUPCAD = pathlib.Path(__file__).resolve().parent.parent / "zig-out" / "bin" / "kupcad"

PI = math.pi
# A disc of radius 1 centred so far from the axis, the part past the axis cut off, turned.
SPINDLE = (
    "(circle(r: 1, segments: 64).translate({}, 0) - square(4, 4).translate(-4, -2))"
    ".revolve(segments: 64)"
)


def spindle_volume(centre):
    """The volume `SPINDLE` sweeps: 2 pi times the moment of the disc's part about the axis."""
    half = math.acos(-centre)
    segment = half - math.sin(half) * math.cos(half)
    return 2 * PI * (centre * segment + 2 / 3 * math.sin(half) ** 3)


# Each model: its script, the faces and solids its STEP holds, and its exact volume.
MODELS = {
    "box": ("cube(2, 3, 4)", 6, 1, 24),
    "cylinder": ("cylinder(r: 2, h: 5)", 4, 1, PI * 4 * 5),
    "sphere": ("sphere(r: 3)", 2, 1, 4 / 3 * PI * 27),
    "cone": ("cylinder(r1: 2, r2: 1, h: 3)", 4, 1, PI * 3 / 3 * (4 + 2 + 1)),
    "slab": (
        "polygon([[0, 0], [10, 0], [10, 10], [0, 10], [2, 2], [2, 4], [4, 4], [4, 2]], paths: [[0, 1, 2, 3], [4, 5, 6, 7]]).extrude(3)",
        10,
        1,
        96 * 3,
    ),
    "drum": ("circle(r: 2).extrude(5)", 4, 1, PI * 4 * 5),
    # A full turn's planar caps are one face each, bounded by whole circles, as the
    # primitives' (2 cylinder halves + 2 annuli; Locus `sweep.planeWhole`)
    "ring": ("square(2, 3).translate(1, 0).revolve(segments: 64)", 6, 1, PI * (9 - 1) * 3),
    # A disc past its axis cut there and turned, its larger part an apple and its smaller a
    # lemon: DEGENERATE_TOROIDAL_SURFACE's outer sheet and inner, split at the seam and the
    # turn (the lemons `EITHER_WAY_OUT`)
    "apple": (SPINDLE.format(0.5), 4, 1, spindle_volume(0.5)),
    "lemon": (SPINDLE.format(-0.5), 4, 1, spindle_volume(-0.5)),
    # The same mirrored, the frame left-handed
    "lemon_mirrored": (
        SPINDLE.format(-0.5) + ".mirror(x: 1).translate(1, 2, 3)",
        4,
        1,
        spindle_volume(-0.5),
    ),
    # 2 cone halves + 1 whole disc
    "spun_cone": ("polygon([[0, 0], [2, 0], [0, 3]]).revolve(segments: 64)", 3, 1, PI * 4 * 3 / 3),
    "moved": ("cube(2, 3, 4).translate(1, 2, 3).rotate(30, 40, 50)", 6, 1, 24),
    # Two cubes overlapping at a corner: three faces of each notched, three of each whole
    "corner_union": ("cube(2, 2, 2) + cube(2, 2, 2).translate(1, 1, 1)", 12, 1, 8 + 8 - 1),
    # A cube-shaped void: one solid of two shells, the inner one facing in
    "void": ("cube(4, 4, 4) - cube(2, 2, 2).translate(1, 1, 1)", 12, 1, 64 - 8),
    # A box with a void beside a cube: written by its parts, one with its void
    "void_and_apart": (
        "(cube(4, 4, 4) - cube(2, 2, 2).translate(1, 1, 1)) + cube(1, 1, 1).translate(6, 0, 0)",
        18,
        2,
        64 - 8 + 1,
    ),
    # Two cubes sharing an edge: two solids, each keeping its own copy of the edge
    "edge_touching": ("cube(1, 1, 1) + cube(1, 1, 1).translate(1, 1, 0)", 12, 2, 2),
    # The plane 2x + y + 2z = 1 (the normal 3 long, the offset along its unit) takes a
    # corner off: a tetrahedron of legs 1/2, 1, 1/2, its volume a sixth of their product
    "slanted_cut": (
        "cube(2, 2, 2).trim_by_plane(normal: [2, 1, 2], offset: 1.0 / 3)",
        7,
        1,
        8 - 0.5 * 1 * 0.5 / 6,
    ),
}
# The models whose volume OpenCascade may read negative, its size alone checked: it takes a
# DEGENERATE_TOROIDAL_SURFACE for a plain torus, its normal the parametrization's, where ISO
# 10303-42 (4.5.64, NOTE 1) has the inner sheet's point out of the volume, against the
# parametrization's. A lemon's faces, written to the standard, come out facing in where its
# shape healing does not turn the solid: of a disc centred at -0.5 in most places, at the
# other centres tried in none. The sense written is held by Locus's own test ("step: a
# lemon's faces ...").
EITHER_WAY_OUT = {"lemon", "lemon_mirrored"}
VOLUME_TOLERANCE = 1e-6
# The chordal deflection a shape is triangulated to when its volume is measured on its
# triangles (`problems`' `triangulated`), relative to its box's diagonal; the triangles lie
# off a curved face by at most that, so the volume is off by at most it times the curved
# faces' area (a plane's triangles are the face). OpenCascade's mesher refuses a deflection
# under its confusion (1e-7), which a shape under a hundredth across would ask for (an
# intersection 3.7e-3 across, 2026-11-19): such a shape is meshed to the confusion, and the
# volume allowed that deflection. The angle each chord may turn by, in radians.
DEFLECTION = 1e-5
ANGULAR_DEFLECTION = 0.1


def read(path):
    """The shape OpenCascade reads from the STEP file at `path`, and whether its reader's
    check list holds anything (a fail or a warning) from loading it."""
    reader = STEPControl_Reader()
    if reader.ReadFile(str(path)) != IFSelect_RetDone:
        raise ValueError("not read")
    complained = not reader.WS().ModelCheckList().IsEmpty(False)
    if reader.TransferRoots() == 0:
        raise ValueError("no shape transferred")
    return reader.OneShape(), complained


def count_of(shape, kind):
    """How many sub-shapes of `kind` the shape has."""
    count = 0
    explorer = TopExp_Explorer(shape, kind)
    while explorer.More():
        count += 1
        explorer.Next()
    return count


def reported(path):
    """The counts the writer put in the file's FILE_DESCRIPTION, by name (`faces`,
    `solids`, ...), or None when the header has none."""
    text = pathlib.Path(path).read_text()
    match = re.search(r"FILE_DESCRIPTION\(\('KupCAD B-Rep export','([^']*)'\)", text)
    if match is None:
        return None
    return {name: int(n) for n, name in re.findall(r"(\d+) (\w+)", match.group(1))}


def problems(path, faces, solids, volume, slack=None, triangulated=False, either_way_out=False):
    """What is wrong with the STEP file at `path`, which should read as a valid shape of
    `faces` faces, `solids` solids and `volume`, to `slack` (by default, VOLUME_TOLERANCE
    of it). `triangulated` measures the volume on the shape's triangles, closed by the
    nodes its faces share along each edge, to DEFLECTION over its curved area as well: for a
    shape whose faces, each rebuilt from its own region, need not close. `either_way_out`
    takes the volume's size alone (`EITHER_WAY_OUT`)."""
    try:
        shape, complained = read(path)
    except (ValueError, RuntimeError) as err:
        return [f"OpenCascade refused it: {err}"]
    found = []
    if complained:
        found.append("the reader's check list is not empty (its messages are above)")
    if not BRepCheck_Analyzer(shape).IsValid():
        found.append("the shape is not valid")
    count = count_of(shape, TopAbs_FACE)
    if count != faces:
        found.append(f"{count} faces, not {faces}")
    if count_of(shape, TopAbs_SOLID) != solids:
        found.append(f"{count_of(shape, TopAbs_SOLID)} solids, not {solids}")
    report = reported(path)
    if report is None:
        found.append("no report in the header")
    else:
        if report.get("faces") != count:
            found.append(
                f"the header reports {report.get('faces')} faces, OpenCascade finds {count}"
            )
        solids = count_of(shape, TopAbs_SOLID)
        if report.get("solids") != solids:
            found.append(
                f"the header reports {report.get('solids')} solids, OpenCascade finds {solids}"
            )
    allowed = VOLUME_TOLERANCE * volume if slack is None else slack
    props = GProp_GProps()
    if triangulated:
        box = Bnd_Box()
        BRepBndLib.Add_s(shape, box)
        diagonal = box.CornerMin().Distance(box.CornerMax())
        deflection = max(DEFLECTION * diagonal, Precision.Confusion_s())
        BRepMesh_IncrementalMesh(shape, deflection, False, ANGULAR_DEFLECTION, False)
        allowed += deflection * curved_area(shape)
        BRepGProp.VolumeProperties_s(shape, props, False, False, True)
    else:
        BRepGProp.VolumeProperties_s(shape, props)
    measured = abs(props.Mass()) if either_way_out else props.Mass()
    if abs(measured - volume) > allowed:
        found.append(f"volume {props.Mass()}, not {volume}")
    return found


def curved_area(shape):
    """The area of `shape`'s faces other than planes."""
    total = 0.0
    faces = TopExp_Explorer(shape, TopAbs_FACE)
    while faces.More():
        face = TopoDS.Face(faces.Current())
        if BRepAdaptor_Surface(face).GetType() != GeomAbs_Plane:
            props = GProp_GProps()
            BRepGProp.SurfaceProperties_s(face, props)
            total += props.Mass()
        faces.Next()
    return total


def build(script, *args):
    result = subprocess.run(
        [str(KUPCAD), "build", str(script), *args], capture_output=True, text=True
    )
    if result.returncode != 0:
        sys.stderr.write(result.stdout + result.stderr)
        raise SystemExit(f"kupcad build {script.name} {' '.join(args)} failed")


def main():
    failed = False
    with tempfile.TemporaryDirectory(prefix="kupcad-step-") as tmp:
        tmp = pathlib.Path(tmp)
        for name, (source, faces, solids, volume) in MODELS.items():
            script = tmp / f"{name}.kup"
            script.write_text(f"CAD.config(engine: :brep)\n{source}\n")
            out = tmp / f"{name}.step"
            build(script, "-o", str(out))
            found = problems(out, faces, solids, volume, either_way_out=name in EITHER_WAY_OUT)
            if found:
                failed = True
                print(f"{out.name}: {len(found)} problems", file=sys.stderr)
                for problem in found:
                    print(f"  {problem}", file=sys.stderr)
            else:
                print(f"{out.name}: valid")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
