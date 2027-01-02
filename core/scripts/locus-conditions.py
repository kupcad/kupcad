"""Whether the tests hold each condition that a range of commits wrote into Locus: every `if`
forced true and forced false, and every part of an `and` or an `or` taken out, one at a time, and
some test must fail. From the repository root:

    python3 core/scripts/locus-conditions.py run --since d1db1f09 --out FOLDER
    python3 core/scripts/locus-conditions.py run --since origin/main --file 'boolean/*' --out FOLDER
    python3 core/scripts/locus-conditions.py report FOLDER

A run that was stopped goes on with `--go-on` and a new --work.

A site is a condition on a line that `git blame` gives to a commit after --since. All of them are
written into one copy of the package and one ReleaseSafe test program, in which MUTANT picks
the one that is live. A first run of every test, each in a process of its own, notes which
conditions it sees come out both ways; then each mutant is asked of the tests that see it differ,
the quickest first, until one fails, for at most --budget seconds of tests.

What nothing kills is one of three: a rule no test holds (write the test), a shortcut that only
saves time (`complexity_test.zig`'s ground, if it is meant to stay), or a condition that is always
so (take it out). The report lists them by the commit that wrote them, commits of which not one
condition is held first: those are fixes a later change could undo unseen.

The band and tie sites have a sweep of their own, locus-mutants.py, whose parser this uses, and
test-locus-pool.py's test client. lang-mutants.py is this sweep over the rest of the core. Zig 0.17 on the PATH; no package beyond the standard library.
"""

import argparse
import collections
import concurrent.futures
import fnmatch
import importlib.util
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import threading
import time
import typing

HERE = pathlib.Path(__file__).resolve().parent
LOCUS = HERE.parent / "src" / "locus"
# Conditions the compiler must know, which no mutant can stand in for
FIXED = re.compile(
    r"\bcomptime\b|@TypeOf|@typeInfo|@hasDecl|@hasField|\bbuiltin\.|@inComptime|\bT\b"
)
# A loop or a labelled block as an operand, whose end this parser does not look for
BLOCK = re.compile(r"\s*(?:for|while|switch)\b|.*:$", re.DOTALL)
# Where an operand's text ends on its left and on its right, brackets aside
LEFT = re.compile(
    r"(?:[;,{]|=>|(?<![=<>!])=(?![=>])|\breturn\b|\belse\b|\borelse\b|\bcatch\b|\|)\s*$"
)
RIGHT = re.compile(r"[;,{}]|\belse\b|\borelse\b|\bcatch\b|\band\b|\bor\b")
# How long a test may take with nothing live, in seconds
TRACE_LIMIT = 900.0
# How the report names the kinds of site that are no condition (lang-mutants.py's)
KINDS = {"statement": "taken out", "boundary": "the other way where the two are equal"}
RUNTIME = """//! Written by core/scripts/locus-conditions.py into a copy of the package: the mutants of its
//! conditions. `MUTANT=<id>` makes one live; with `MUTANT_TRACE` each mutant that would
//! change a value is printed once (`@@infect`).
const std = @import("std");

const MUTANTS = @MUTANTS@;
var state: std.atomic.Value(i64) = .init(-2);
var tracing: std.atomic.Value(bool) = .init(false);
var seen: [MUTANTS]std.atomic.Value(bool) = @splat(.init(false));

fn read() i64 {
    @branchHint(.cold);
    const env = std.testing.environ;
    tracing.store(env.getPosix("MUTANT_TRACE") != null, .release);
    const v: i64 = if (env.getPosix("MUTANT")) |s| std.fmt.parseInt(i64, s, 10) catch -1 else -1;
    state.store(v, .release);
    return v;
}

fn infect(k: u32) void {
    if (seen[k].load(.monotonic)) return;
    if (!seen[k].swap(true, .monotonic)) std.debug.print("@@infect {d}\\n", .{k});
}

/// `c`, or `to` when mutant `k` is live.
pub fn set(comptime k: u32, comptime to: bool, c: bool) bool {
    var live = state.load(.monotonic);
    if (live == -2) live = read();
    if (live == k) return to;
    if (live == -1 and c != to and tracing.load(.monotonic)) infect(k);
    return c;
}
"""


def script(name: str) -> typing.Any:
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), HERE / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


mutants = script("locus-mutants")
pool = script("test-locus-pool")


class Site(typing.NamedTuple):
    """A boolean expression, and what it is forced to: an `if` both ways, a part out of an `and`
    true and out of an `or` false."""

    path: str
    start: int
    end: int
    line: int
    to: tuple[bool, ...]
    what: str
    text: str


def bracket_before(m: str, at: int) -> int:
    """The opening of the bracket that closes just before `at`."""
    depth = 0
    for i in range(at - 1, -1, -1):
        if m[i] in ")]}":
            depth += 1
        elif m[i] in "([{":
            depth -= 1
            if depth == 0:
                return i
    raise ValueError("unopened")


def left_end(m: str, at: int) -> int:
    """Where the operand that ends at `at` starts."""
    i = at
    while i > 0:
        if m[i - 1] in ")]}":
            opened = bracket_before(m, i)
            # The head of an `if`, a `while` or a `for`: the operand is what comes after it
            if m[i - 1] == ")" and re.search(r"\b(?:if|while|for|switch)\s*$", m[:opened][-12:]):
                break
            i = opened
            continue
        # Nothing ends between the two characters of `==` or `=>`, or inside a name
        whole = not (m[i - 1] == "=" and m[i] in "=>") and not (m[i - 1] + m[i]).isidentifier()
        if m[i - 1] in "([" or (whole and LEFT.search(m[max(0, i - 10) : i])):
            break
        if re.search(r"\b(?:and|or)\s$", m[max(0, i - 5) : i]):
            break
        i -= 1
    while i < at and m[i].isspace():
        i += 1
    return i


def right_end(m: str, at: int) -> int:
    """Where the operand that starts at `at` ends."""
    i = at
    while i < len(m):
        opens = m[i] == "{" and (m[i - 1] in ".}" or m[at:i].strip() == "")
        if m[i] in "([" or opens:
            i = mutants.close_paren(m, i)
            continue
        if m[i] in ")]" or RIGHT.match(m, i):
            break
        i += 1
    while i > at and m[i - 1].isspace():
        i -= 1
    return i


def sites_of(path: str, text: str) -> list[Site]:
    m = mutants.mask(text)
    spans = [(a, b) for _, a, b in mutants.functions(m)]
    found: dict[tuple[int, int], Site] = {}

    def add(a: int, b: int, to: tuple[bool, ...], what: str) -> None:
        inside = any(x <= a and b <= y for x, y in spans)
        if b <= a or not inside or FIXED.search(m[a:b]) or BLOCK.match(m[a:b]) or (a, b) in found:
            return
        line = text.count("\n", 0, a) + 1
        found[a, b] = Site(path, a, b, line, to, what, " ".join(text[a:b].split())[:120])

    for x in re.finditer(r"\bif\s*\(", m):
        if m[: x.start()].rstrip().endswith("comptime"):
            continue
        end = mutants.close_paren(m, x.end() - 1)
        # An optional or an error taken apart has no boolean to force
        if not m[end:].lstrip().startswith("|"):
            add(x.end(), end - 1, (True, False), "if")
    for x in re.finditer(r"\b(and|or)\b", m):
        to = (x.group(1) == "and",)
        add(left_end(m, x.start()), len(m[: x.start()].rstrip()), to, x.group(1))
        start = x.end() + len(m[x.end() :]) - len(m[x.end() :].lstrip())
        add(start, right_end(m, start), to, x.group(1))
    return sorted(found.values(), key=lambda s: (s.start, -s.end))


def blamed(package: "Package", path: str, since: str) -> dict[int, str]:
    """The lines of a file written after `since`, and by which commit."""
    run = subprocess.run(
        ["git", "blame", "-w", "-M", "--porcelain", f"{since}..HEAD", "--", f"src/{path}"],
        cwd=package.root,
        check=True,
        capture_output=True,
        text=True,
    )
    lines, old = {}, set()
    commit = ""
    for row in run.stdout.splitlines():
        if head := re.match(r"([0-9a-f]{40}) \d+ (\d+)", row):
            commit, line = head.group(1), int(head.group(2))
            lines[line] = commit
        elif row == "boundary":
            old.add(commit)
    return {n: c for n, c in lines.items() if c not in old}


class Package:
    """What is swept: Locus here, the rest of the core in lang-mutants.py."""

    root = LOCUS
    # Under src/: helpers of the tests, and what is no part of the test program
    skipped = frozenset(
        {"test_moves.zig", "test_helpers.zig", "test_alloc.zig", "fuzz_test.zig"}
        | {"construct/test_bodies.zig", "boolean/step_corpus.zig", "fixtures/malformed.zig"}
        | {"spatial/scan.zig", "check.zig", "work.zig"}
    )
    # Installs the test program in the copy
    build_step = mutants.BUILD_STEP

    def paths(self) -> list[str]:
        """The files swept, under src/: git's, as a blame has none for another's."""
        listed = subprocess.run(
            ["git", "ls-files", "src"], cwd=self.root, check=True, capture_output=True, text=True
        )
        found = [p.removeprefix("src/") for p in listed.stdout.split() if p.endswith(".zig")]
        return [p for p in found if not p.endswith("_test.zig") and p not in self.skipped]

    def sites(self, path: str, text: str) -> list[Site]:
        return sites_of(path, text)

    def wrap(self, site: Site, first: int) -> tuple[str, str]:
        """What goes before and after the site's text, its mutants numbered from `first`."""
        head = "".join(f"__m.set({first + k}, {str(t).lower()}, " for k, t in enumerate(site.to))
        return head, ")" * len(site.to)

    def copy(self, work: pathlib.Path) -> pathlib.Path:
        """A copy of the package at `work`, or the one already there: where it is built."""
        if not work.exists():
            shutil.copytree(self.root, work, ignore=shutil.ignore_patterns(".zig-cache", "zig-out"))
            self.add_step(work)
        return work

    def add_step(self, copy: pathlib.Path) -> None:
        build = (copy / "build.zig").read_text()
        anchor = "    const test_step = b.step("
        # Before the last: the language's wasm build has one too
        at = build.rfind(anchor)
        assert at >= 0, "build.zig changed: the test step's line is gone"
        (copy / "build.zig").write_text(build[:at] + self.build_step + build[at:])


def scan(package: Package, args: argparse.Namespace) -> list[tuple[Site, str]]:
    src = package.root / "src"
    # Tests may be as they are: none is a site
    diff = ["git", "diff", "--quiet", "HEAD", "--", "src", ":!*_test.zig"]
    if subprocess.run(diff, check=False, cwd=package.root).returncode:
        sys.exit("the sources have uncommitted changes: the blame would not fit the text")
    paths = package.paths()
    if args.file:
        paths = [p for p in paths if any(fnmatch.fnmatch(p, f) for f in args.file)]
    with concurrent.futures.ThreadPoolExecutor(8) as workers:
        blames = dict(
            zip(paths, workers.map(lambda p: blamed(package, p, args.since), paths), strict=True)
        )
    found = []
    for path in paths:
        own = package.sites(path, (src / path).read_text())
        found += [(s, blames[path][s.line]) for s in own if s.line in blames[path]]
    return found


def write(
    package: Package, work: pathlib.Path, numbered: list[tuple[int, Site]]
) -> dict[str, list[tuple[int, int]]]:
    """The sites written into the copy at `work`. Each file's (line, site)."""
    lines: dict[str, list[tuple[int, int]]] = {}
    by_file: dict[str, list[tuple[int, Site]]] = {}
    for number, site in numbered:
        by_file.setdefault(site.path, []).append((number, site))
    for path in by_file:
        text = (package.root / "src" / path).read_text()
        edits = []
        for number, s in by_file.get(path, []):
            head, tail = package.wrap(s, 2 * number)
            edits.append((s.start, 1, s.start - s.end, head, number))
            edits.append((s.end, 0, s.end - s.start, tail, number))
        # Two sites of one span: the first is outside the other
        edits.sort(key=lambda e: (*e[:3], e[4] if e[1] else -e[4]))
        out, at, row = [], 0, 1
        for pos, opens, _, piece, number in edits:
            row += text.count("\n", at, pos)
            out += [text[at:pos], piece]
            at = pos
            if opens:
                lines.setdefault(path, []).append((row, number))
        out += [text[at:], f'\nconst __m = @import("{"../" * path.count("/")}mutant.zig");\n']
        (work / "src" / path).write_text("".join(out))
    count = 2 * (max((n for n, _ in numbered), default=0) + 1)
    (work / "src" / "mutant.zig").write_text(RUNTIME.replace("@MUTANTS@", str(count)))
    return lines


def build(
    package: Package, args: argparse.Namespace, work: pathlib.Path, sites: list[Site]
) -> tuple[pathlib.Path, set[int]]:
    """The test program with every site that compiles, and those left out."""
    out: set[int] = set()
    while True:
        lines = write(package, work, [(n, s) for n, s in enumerate(sites) if n not in out])
        command = ["nice", "-n", "10", args.zig, "build", "mutants-bin", "-Doptimize=ReleaseSafe"]
        command += ["--prefix", str(work / "out")]
        if args.cache:
            command += ["--cache-dir", args.cache]
        run = subprocess.run(command, check=False, cwd=work, capture_output=True, text=True)
        if run.returncode == 0:
            return work / "out" / "bin" / "test", out
        bad = set()
        at = r"src/([\w/]+\.zig):(\d+):\d+: (?:error|note: called at comptime)"
        for path, row in re.findall(at, run.stderr):
            near = [n for r, n in lines.get(path, []) if r == int(row)]
            # An error under a site's own line: the nearest above, and all on its line
            if not near and (above := [r for r, _ in lines.get(path, []) if r < int(row)]):
                near = [n for r, n in lines[path] if r == max(above)]
            bad |= set(near)
        if not bad:
            sys.exit(f"{run.stderr[-6000:]}\nthe sites do not build")
        out |= bad
        print(f"left out {len(bad)}, {len(out)} in all: they do not compile", file=sys.stderr)


class Asked(typing.NamedTuple):
    failed: bool
    seconds: float
    text: str
    # Stopped by its limit, not by a failure: a hang, or a machine too busy to tell
    late: bool


def ask(
    binary: pathlib.Path,
    work: pathlib.Path,
    name: str,
    tests: list[int],
    env: dict[str, str],
    limit: float,
) -> list[Asked]:
    """The tests in one process, until one fails; a process that dies or runs out has failed."""
    suite = pool.Suite(name, [])
    suite.cmd = [
        "env",
        *(f"{k}={v}" for k, v in env.items()),
        str(binary),
        "--listen=-",
        "--seed=0x1",
    ]
    err = work / f"{name}.err"
    runner = pool.Runner(suite, work, err)
    answers = []
    for test in tests:
        started = time.monotonic()
        late = threading.Event()

        def stop(event: threading.Event = late) -> None:
            event.set()
            runner.p.kill()

        timer = threading.Timer(limit, stop)
        timer.start()
        try:
            status, errors, leaks, text = runner.run(test)
            failed = bool(status == pool.FAIL or errors or leaks)
        except (pool.Died, OSError):
            failed, text = True, runner.tail(0)
        finally:
            timer.cancel()
        answers.append(Asked(failed, time.monotonic() - started, text, late.is_set()))
        if failed:
            break
    runner.p.kill()
    runner.p.wait()
    runner.err.close()
    err.unlink()
    return answers


def run(package: Package, args: argparse.Namespace) -> None:
    folder = args.out.resolve()
    folder.mkdir(parents=True, exist_ok=True)
    work = (args.work or folder / "work").resolve()
    found = scan(package, args)
    sites = [s for s, _ in found]
    print(f"{len(sites)} conditions, {sum(len(s.to) for s in sites)} mutants", file=sys.stderr)
    if args.list:
        for s, commit in found:
            print(f"{s.path}:{s.line}\t{commit[:8]}\t{s.what}\t{s.text}")
        return
    work = package.copy(work)
    binary, out = build(package, args, work, sites)
    probe = pool.Suite("names", [])
    probe.cmd = [str(binary), "--listen=-"]
    runner = pool.Runner(probe, work, work / "names.err")
    names = runner.names()
    runner.close()
    started = time.monotonic()

    def trace(test: int) -> Asked:
        env = {"MUTANT_TRACE": "1"}
        return ask(binary, work, f"trace-{test}", [test], env, TRACE_LIMIT)[0]

    with concurrent.futures.ThreadPoolExecutor(args.jobs) as workers:
        clean = list(workers.map(trace, range(len(names))))
    seeing: dict[int, list[int]] = {}
    for test, answer in enumerate(clean):
        # The rules that read the sources fail on the copy with nothing live
        if not answer.failed:
            for k in re.findall(r"@@infect (\d+)", answer.text):
                seeing.setdefault(int(k), []).append(test)
    red = [names[t] for t, a in enumerate(clean) if a.failed]
    print(
        f"{len(names)} tests in {time.monotonic() - started:.0f} s, {len(red)} fail with nothing live and judge nothing: {red}",
        file=sys.stderr,
    )
    results = before(folder) if args.go_on else []
    told = collections.Counter(
        (r["path"], r["line"], r["what"], r["to"], r["text"]) for r in results
    )
    asked = []
    for n, s in enumerate(sites):
        if n in out:
            continue
        for k, t in enumerate(s.to):
            key = (s.path, s.line, s.what, t, s.text)
            if told[key]:
                told[key] -= 1
            else:
                asked.append((n, k, t))
    if told.total():
        sys.exit(f"{told.total()} earlier results are of other code: start anew, without --go-on")
    total = len(results) + len(asked)
    lock = threading.Lock()

    def judge(one: tuple[int, int, bool]) -> None:
        number, k, to = one
        s, commit = found[number]
        tests = sorted(seeing.get(2 * number + k, []), key=lambda t: clean[t].seconds)
        spent, chosen = 0.0, []
        for t in tests:
            if spent > args.budget:
                break
            spent += clean[t].seconds
            chosen.append(t)
        fate, by = "unseen", ""
        if chosen:
            limit = max(20.0, 10 * max(clean[t].seconds for t in chosen))
            env = {"MUTANT": str(2 * number + k)}
            answers = ask(binary, work, f"m{2 * number + k}", chosen, env, limit)
            fate = "survived" if len(chosen) == len(tests) else "survived the budget"
            if answers[-1].failed:
                fate = "timed out" if answers[-1].late else "killed"
                by = names[chosen[len(answers) - 1]]
        with lock:
            results.append(
                {
                    "path": s.path,
                    "line": s.line,
                    "commit": commit,
                    "what": s.what,
                    "to": to,
                    "text": s.text,
                    "fate": fate,
                    "by": by,
                    "tests": len(tests),
                }
            )
            if len(results) % 200 == 0:
                print(
                    f"{len(results)} of {total}, {time.monotonic() - started:.0f} s",
                    file=sys.stderr,
                    flush=True,
                )
                save(folder, results)

    with concurrent.futures.ThreadPoolExecutor(args.jobs) as workers:
        list(workers.map(judge, asked))
    save(folder, results)
    print(
        f"done in {time.monotonic() - started:.0f} s; {len(out)} conditions do not compile as mutants",
        file=sys.stderr,
    )
    report(folder)


def before(folder: pathlib.Path) -> list[dict[str, typing.Any]]:
    """An earlier run's results in `folder`, but for those out of time, which are asked again."""
    told = folder / "results.json"
    earlier = json.loads(told.read_text()) if told.exists() else []
    return [r for r in earlier if r["fate"] != "timed out"]


def save(folder: pathlib.Path, results: list[dict[str, typing.Any]]) -> None:
    (folder / "results.json").write_text(json.dumps(results, indent=0))


def report(folder: pathlib.Path) -> None:
    results = json.loads((folder / "results.json").read_text())
    by_commit: dict[str, list[dict[str, typing.Any]]] = {}
    for r in results:
        by_commit.setdefault(r["commit"], []).append(r)
    fates: dict[str, int] = {}
    for r in results:
        fates[r["fate"]] = fates.get(r["fate"], 0) + 1
    print(f"{len(results)} mutants: " + ", ".join(f"{n} {f}" for f, n in sorted(fates.items())))

    def held(rows: list[dict[str, typing.Any]]) -> int:
        return sum(r["fate"] == "killed" for r in rows)

    for commit, rows in sorted(
        by_commit.items(), key=lambda c: (held(c[1]) > 0, -(len(c[1]) - held(c[1])))
    ):
        subject = subprocess.run(
            ["git", "log", "-1", "--format=%h %s", commit],
            check=False,
            cwd=HERE,
            capture_output=True,
            text=True,
        ).stdout.strip()
        print(f"\n{subject}\n  {held(rows)} of {len(rows)} held")
        for r in sorted(rows, key=lambda r: (r["path"], r["line"])):
            if r["fate"] != "killed":
                kind = KINDS.get(r["what"], f"out of an `{r['what']}`, {str(r['to']).lower()}")
                kind = f"forced {str(r['to']).lower()}" if r["what"] == "if" else kind
                print(
                    f"  {r['path']}:{r['line']} {kind}: {r['fate']}, {r['tests']} tests see it: {r['text']}"
                )


def main(package: Package, about: str) -> None:
    parser = argparse.ArgumentParser(
        description=about, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    commands = parser.add_subparsers(dest="command", required=True)
    command = commands.add_parser("run")
    command.add_argument("--since", required=True, help="the commit whose lines are not asked")
    command.add_argument("--file", action="append", help="only these files under src/ (a glob)")
    command.add_argument("--out", type=pathlib.Path, required=True, help="where the results go")
    command.add_argument(
        "--work", type=pathlib.Path, help="the copy of the package, new (in --out)"
    )
    command.add_argument("--cache", help="Zig's cache folder")
    command.add_argument("--budget", type=float, default=60, help="seconds of tests for a mutant")
    command.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 2) - 2))
    command.add_argument(
        "--go-on",
        action="store_true",
        help="keep what an earlier run of the same code left in --out, and ask the rest",
    )
    command.add_argument("--list", action="store_true", help="the conditions alone")
    command.add_argument("--zig", default="zig")
    command = commands.add_parser("report")
    command.add_argument("out", type=pathlib.Path)
    args = parser.parse_args()
    if args.command == "report":
        report(args.out)
    else:
        run(package, args)


if __name__ == "__main__":
    main(Package(), __doc__)
