"""Runs a probe of Locus, a program that builds many drawn cases and reports each as a line, and
compares what two commits answer (core/src/locus/docs/developing.md). A probe is one Zig file over
core/src/locus/test/probe/probe.zig; example.zig beside it is one to copy. From the repository root:

    python3 core/scripts/locus-probe.py run PROBE.zig                   this tree
    python3 core/scripts/locus-probe.py run PROBE.zig --seed 7 --count 20000
    python3 core/scripts/locus-probe.py run PROBE.zig --case 41         one case, its lines printed
    python3 core/scripts/locus-probe.py compare PROBE.zig origin/main   against this tree
    python3 core/scripts/locus-probe.py compare PROBE.zig A B           two commits
    python3 core/scripts/locus-probe.py without origin/main             do its new tests hold it?
    python3 core/scripts/locus-probe.py oracles                         the operations' own probes

`run` counts the outcomes: sound, wrong (off the probe's own calculation), invalid (the kernel's
own rules fail the body) and refused, by code; and the cases whose answer hangs on the way they were
asked (turned, mirrored, reordered). `compare` counts the cases whose outcome changed, the sound
ones lost first, and names some of each. The same probe is built over both commits, so it may use
only what both have.

`without` checks that the tests added since a commit hold the change: each source file changed
since is put back in turn, then all of them at once, and every added test must fail in one of these.
One not seen to is named, and the exit code is 1. A file whose new names the others or the tests use
does not compile put back, so a test that only it holds needs the fix undone by hand.

`oracles` runs the probes kept beside example.zig, one for each kind of operation, whose answers
come from formulas and exact clipping: a wrong or invalid result fails, and so does a count of
outcomes other than those in test/probe/oracles.txt, more refusals and fewer alike (--bless writes
them, and the change's message names why). With --seed another than its own it draws new cases and
only a wrong or invalid one fails; --times draws more of them.

Builds are ReleaseSafe, run at low priority under --limit seconds, and kept under
core/.zig-cache/probe, with each run's lines in a log there. Zig 0.17 on the PATH (or
--zig); no Python package beyond the standard library.
"""

import argparse
import collections
import concurrent.futures
import hashlib
import io
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import typing

ROOT = pathlib.Path(__file__).resolve().parents[2]
LOCUS = pathlib.PurePosixPath("core/src/locus")
# Not under core/src: a test of core reads every source there
WORK = ROOT / "core" / ".zig-cache" / "probe"
TREE = "this tree"
# How far two measures of one sound body may differ, relative to their size, and be the same
SAME = 1e-9
# How many cases of each kind are named
SHOWN = 5
# The operations' own probes and how many cases each draws, about half a minute on a fast core
ORACLES = {"sketches": 12000, "sweeps": 20000, "slices": 50000, "solids": 2400}
ORACLES_SEED = 1
BASELINE = ROOT / LOCUS / "test" / "probe" / "oracles.txt"
# The changes, worst first; the rest follow by count
WORST = ["sound -> wrong", "sound -> invalid", "sound -> refused"]


class Row(typing.NamedTuple):
    """One line of a probe: what became of a case asked one way."""

    outcome: str
    code: str
    counts: tuple[str, str, str]
    volume: float
    area: float
    off: str


Key = tuple[str, int, str]


def git(*args: str) -> bytes:
    run = subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True)
    if run.returncode:
        sys.exit(run.stderr.decode().strip())
    return run.stdout


def source(rev: str) -> pathlib.Path:
    """The folder of Locus's sources at `rev`, taken out of git once."""
    if rev == TREE:
        return ROOT / LOCUS / "src"
    commit = git("rev-parse", "--verify", f"{rev}^{{commit}}").decode().strip()
    out = WORK / "trees" / commit
    if not out.exists():
        partial = out.with_suffix(f".{os.getpid()}")
        with tarfile.open(fileobj=io.BytesIO(git("archive", commit, f"{LOCUS}/src"))) as tar:
            tar.extractall(partial, filter="data")
        partial.rename(out)
    return out / LOCUS / "src"


def build(args: argparse.Namespace, probe: pathlib.Path, rev: str) -> pathlib.Path:
    """The probe built over the kernel at `rev`."""
    src = source(rev)
    name = hashlib.sha256(f"{probe}\n{src}".encode()).hexdigest()[:12]
    out = WORK / "bin" / f"{probe.stem}-{name}"
    out.parent.mkdir(parents=True, exist_ok=True)
    command = [
        *["nice", "-n", "10", args.zig, "build-exe", "-OReleaseSafe"],
        *["--cache-dir", str(WORK / "cache"), f"-femit-bin={out}"],
        *["--dep", "probe", "--dep", "locus", f"-Mroot={probe}"],
        *["--dep", "locus", f"-Mprobe={ROOT / LOCUS / 'test' / 'probe' / 'probe.zig'}"],
        f"-Mlocus={src / 'root.zig'}",
    ]
    if subprocess.run(command).returncode:
        sys.exit(f"{probe.name} does not build over {rev}")
    return out


def rows(args: argparse.Namespace, probe: pathlib.Path, rev: str) -> dict[Key, Row]:
    """The probe's lines over `rev`, by family, case and way."""
    binary = build(args, probe, rev)
    log = WORK / "logs" / f"{binary.name}-{args.seed}-{args.count}-{args.case or 'all'}.log"
    log.parent.mkdir(parents=True, exist_ok=True)
    command = ["nice", "-n", "10", str(binary), str(args.seed), str(args.count)]
    if args.case is not None:
        command.append(str(args.case))
    with log.open("wb") as out:
        try:
            code = subprocess.run(command, stdout=out, stderr=out, timeout=args.limit).returncode
        except subprocess.TimeoutExpired:
            code = None
    print(f"log: {log.relative_to(ROOT)}")
    if code != 0:
        tail = log.read_text(errors="replace").splitlines()[-20:]
        print("\n".join(tail))
        why = f"was stopped after {args.limit} s" if code is None else f"ended with {code}"
        sys.exit(f"{probe.name} over {rev} {why}; its last lines are above")
    found = read(log.read_text(errors="replace"))
    if not found:
        sys.exit(f"{probe.name} over {rev} reported no case")
    return found


def read(text: str) -> dict[Key, Row]:
    found: dict[Key, Row] = {}
    for line in text.splitlines():
        if not line.startswith("@\t"):
            continue
        _, family, case, way, outcome, code, v, e, f, volume, area, off = line.split("\t")
        key = (family, int(case), way)
        if key in found:
            sys.exit(f"{named(key)} is reported twice: give each build a way of its own")
        found[key] = Row(outcome, code, (v, e, f), float(volume), float(area), off)
    return found


def named(key: Key) -> str:
    return f"{key[0]} {key[1]} ({key[2]})"


def near(a: float, b: float) -> bool:
    return abs(a - b) <= SAME * max(abs(a), abs(b)) or a == b


def summary(found: dict[Key, Row]) -> None:
    outcomes = collections.Counter(r.outcome for r in found.values())
    print(f"  {len(found)} builds: " + ", ".join(f"{n} {o}" for o, n in outcomes.most_common()))
    for outcome in ("wrong", "invalid", "refused"):
        codes = collections.Counter(r.code for r in found.values() if r.outcome == outcome)
        if codes:
            print(f"  {outcome}: " + ", ".join(f"{c} {n}" for c, n in codes.most_common()))
    for outcome in ("wrong", "invalid"):
        cases = [f"{named(k)} off {r.off}" for k, r in found.items() if r.outcome == outcome]
        examples(outcome, cases)
    ways: dict[tuple[str, int], set[str]] = collections.defaultdict(set)
    for (family, case, _), row in found.items():
        ways[family, case].add(row.outcome)
    split = [f"{f} {c}: {', '.join(sorted(o))}" for (f, c), o in ways.items() if len(o) > 1]
    print(f"  {len(split)} of {len(ways)} cases come out another way when asked another way")
    examples("depends on the way", split)


def examples(label: str, cases: list[str]) -> None:
    for case in cases[:SHOWN]:
        print(f"    {label}: {case}")


def change(a: Row, b: Row) -> str | None:
    """What changed from `a` to `b`; null when nothing did."""
    if a.outcome != b.outcome:
        return f"{a.outcome} -> {b.outcome}"
    if a.outcome == "refused":
        return None if a.code == b.code else f"refused, {a.code} -> {b.code}"
    if a.counts != b.counts:
        return f"{a.outcome}, other counts of vertices, edges or faces"
    if not (near(a.volume, b.volume) and near(a.area, b.area)):
        return f"{a.outcome}, another volume or area"
    return None


def compare(a: dict[Key, Row], b: dict[Key, Row]) -> None:
    if a.keys() != b.keys():
        print(f"  {len(a.keys() ^ b.keys())} builds are reported by one of the two alone")
    changed = collections.defaultdict(list)
    for key in a.keys() & b.keys():
        if what := change(a[key], b[key]):
            changed[what].append(key)
    order = sorted(changed, key=lambda w: (WORST.index(w) if w in WORST else 9, -len(changed[w])))
    total = sum(map(len, changed.values()))
    print(f"changed: {total} of {len(a.keys() & b.keys())} builds")
    for what in order:
        print(f"  {len(changed[what]):7} {what}")
        for key in sorted(changed[what])[:SHOWN]:
            codes = " -> ".join(r.code for r in (a[key], b[key]) if r.outcome != "sound")
            print(f"            {named(key)} {codes}")


def oracles(args: argparse.Namespace) -> int:
    """The operations' own probes: nothing wrong, and the counts of the baseline."""
    judged = args.seed == ORACLES_SEED and args.times == 1

    def ask(name: str) -> dict[Key, Row]:
        own = argparse.Namespace(**vars(args), count=ORACLES[name] * args.times, case=None)
        return rows(own, ROOT / LOCUS / "test" / "probe" / f"{name}.zig", TREE)

    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        found = dict(zip(ORACLES, pool.map(ask, ORACLES), strict=True))
    counts: collections.Counter[str] = collections.Counter()
    bad = 0
    for name, answers in found.items():
        print(f"{name}, seed {args.seed}:")
        summary(answers)
        bad += sum(r.outcome in ("wrong", "invalid") for r in answers.values())
        counts.update(f"{name}, {k[0]}: {r.outcome} {r.code}" for k, r in answers.items())
    if bad:
        print(f"{bad} builds are wrong or invalid")
    if not judged:
        return 1 if bad else 0
    if args.bless and not bad:
        BASELINE.write_text("".join(f"{what} {n}\n" for what, n in sorted(counts.items())))
    held = dict(line.rsplit(" ", 1) for line in BASELINE.read_text().splitlines())
    moved = [w for w in sorted(held.keys() | counts) if counts[w] != int(held.get(w, 0))]
    for what in moved:
        print(f"  {what}: {held.get(what, 0)} -> {counts[what]}")
    print(f"{len(moved)} counts differ from {BASELINE.relative_to(ROOT)}")
    return 1 if bad or moved else 0


def without(args: argparse.Namespace) -> int:
    """Whether each test added since `args.base` fails with some part of the change taken out."""
    listed = git("diff", "--name-only", "--diff-filter=M", args.base, "--", f"{LOCUS}/src")
    files = args.file or [f for f in listed.decode().split() if is_source(f)]
    names = args.filter or added(args.base)
    if not files or not names:
        sys.exit(f"no {'test' if files else 'source file'} of Locus changed since {args.base}")
    groups = [[], *([f] for f in files), *([files] if len(files) > 1 else [])]
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        judged = list(pool.map(lambda group: put_back(args, group, names), groups))
    if judged[0].ran == 0 or judged[0].failed:
        sys.exit("with the change in, the tests fail or none ran: nothing to judge by")
    print(f"{judged[0].ran} tests run")
    held: set[str] = set()
    unread = 0
    for group, result in zip(groups[1:], judged[1:], strict=True):
        what = group[0].removeprefix(f"{LOCUS}/src/") if len(group) == 1 else "all of them"
        said = "does not compile" if result.ran is None else f"{len(result.failed)} fail"
        print(f"  {what} put back: {said}")
        held |= result.failed
        unread += result.ran is None
    idle = [n for n in names if n not in held]
    print(f"{len(names) - len(idle)} of {len(names)} fail with some of the change taken out")
    for name in idle:
        print(f"  {'NOT SEEN TO FAIL' if unread else 'NEVER FAILS'}: {name}")
    if idle and unread:
        print("  what did not compile says nothing: undo the fix by hand there and run these")
    return 1 if idle else 0


class Ran(typing.NamedTuple):
    """How many tests ran, None when they did not compile, and the names that failed."""

    ran: int | None
    failed: set[str]


def is_source(file: str) -> bool:
    name = pathlib.PurePosixPath(file).name
    return name.endswith(".zig") and not (name.endswith("_test.zig") or name.startswith("test_"))


def added(base: str) -> list[str]:
    """The names of the tests written since `base`, renamed ones among them."""
    diff = git("diff", base, "--", f"{LOCUS}/src").decode()
    return re.findall(r'^\+test "((?:[^"\\]|\\.)*)"', diff, re.MULTILINE)


def put_back(args: argparse.Namespace, group: list[str], names: list[str]) -> Ran:
    """What the tests `names` say in a copy of Locus with the files of `group` as at the base."""
    WORK.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=WORK, prefix="without-") as folder:
        copy = pathlib.Path(folder) / "locus"
        skipped = shutil.ignore_patterns(".zig-cache", "zig-out")
        shutil.copytree(ROOT / LOCUS, copy, ignore=skipped)
        for file in group:
            target = copy / pathlib.PurePosixPath(file).relative_to(LOCUS)
            target.write_bytes(git("show", f"{args.base}:{file}"))
        command = ["nice", "-n", "10", args.zig, "build", "test", "-Doptimize=ReleaseSafe"]
        command += ["--summary", "all", *(f"-Dtest-filter={n}" for n in names)]
        try:
            run = subprocess.run(command, cwd=copy, capture_output=True, timeout=args.limit)
        except subprocess.TimeoutExpired:
            print(f"  stopped after {args.limit} s: a test hangs with {group} put back")
            return Ran(0, set())
    text = (run.stdout + run.stderr).decode(errors="replace")
    # `+- run test 9 pass, 1 fail (10 total)`; a build that failed has no such line
    totals = re.findall(r"run test .*?(\d+) (?:total|pass)", text)
    broken = [line for line in text.splitlines() if line.startswith("error: '")]
    failed = {n for n in names if any(n in line for line in broken)}
    if run.returncode and not failed:
        return Ran(None, set())
    return Ran(sum(map(int, totals)), failed)


def main() -> int:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--zig", default="zig")
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("run", "compare"):
        command = commands.add_parser(name)
        command.add_argument("probe", type=pathlib.Path)
        if name == "compare":
            command.add_argument("base")
            command.add_argument("new", nargs="?", default=TREE)
        command.add_argument("--seed", type=int, default=1)
        command.add_argument("--count", type=int, default=1000)
        command.add_argument("--case", type=int)
        command.add_argument("--limit", type=float, default=300)
    command = commands.add_parser("without")
    command.add_argument("base")
    command.add_argument("--filter", action="append", help="these tests, not the added ones")
    command.add_argument("--file", action="append", help="only this file, from the root")
    command.add_argument("--limit", type=float, default=900)
    command.add_argument("--jobs", type=int, default=3)
    command = commands.add_parser("oracles")
    command.add_argument("--seed", type=int, default=ORACLES_SEED)
    command.add_argument("--times", type=int, default=1, help="so many times the cases")
    command.add_argument("--bless", action="store_true", help="write the counts found")
    command.add_argument("--limit", type=float, default=1800)
    command.add_argument("--jobs", type=int, default=len(ORACLES))
    args = parser.parse_args()

    if args.command == "without":
        return without(args)
    if args.command == "oracles":
        return oracles(args)
    probe = args.probe.resolve()
    revs = [args.base, args.new] if args.command == "compare" else [TREE]
    found = []
    with concurrent.futures.ThreadPoolExecutor(len(revs)) as pool:
        # One tree's source may be the other's too: taken out before, not twice at once
        for rev in revs:
            source(rev)
        runs = [pool.submit(rows, args, probe, rev) for rev in revs]
    for rev, run in zip(revs, runs, strict=True):
        found.append(run.result())
        print(f"{rev}:")
        summary(found[-1])
        if args.case is not None:
            for key, row in found[-1].items():
                print("  ", named(key), *row)
    if args.command == "compare":
        compare(*found)
    return 0


if __name__ == "__main__":
    sys.exit(main())
