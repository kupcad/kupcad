"""Runs Locus's whole check in parallel: its Debug suite, the edge matrix's full tier
(ReleaseSafe), the suite on wasm32 (ReleaseFast, under wasmtime) and the STEP check
(validate-locus-step.py), all tests out of one queue shared by the machine's cores. The same
tests as `pnpm test:locus` and `pnpm check:locus-step` and the nightly's matrix, sooner. Run
`pnpm test:locus:all` from the repository root:

    pnpm test:locus:all                      every check, on the cores less two
    pnpm test:locus:all --jobs 6             with 6 workers (or KUPCAD_TEST_JOBS=6)
    pnpm test:locus:all --only suite,step    some of suite, step, matrix, wasm
    pnpm test:locus:all --only wasm --wasm-optimize debug     wasm32 with its safety checks
    pnpm test:locus:all --out DIR            the logs kept in DIR (a new directory)
    pnpm test:locus:all --times FILE         the last run's times read and written there

It needs wasmtime for wasm, and for step the OpenCascade bindings (`pip install -r
core/scripts/requirements.txt`). Prints one line a check, the output of each test that
failed, and exits 1 when any check is not green.

Each suite is compiled once, with the flags and the options file `zig build` itself uses
(read from `zig build check --verbose`), and driven over the test runner's own protocol
(std.zig.Server), as `zig build test` drives it. So a test runs by the same runner and is
judged as the build judges it (failed, leaked or logged an error: red); which process runs it
and in what order differ. The longest tests start first, by the last run's times; a test
without one counts as long.

Every test the binary lists must report exactly once. A test process that dies fails the
test it ran, and the next test gets a new process.

`suite` also runs the probe module's few tests (`zig build test-probe`), as `zig build test` does.

The STEP check reads the files the suite's tests write (-Dstep-corpus), so no test runs
twice for it: the files of the tests validate-locus-step.py's FILTERS name, the set it writes
when run alone, read by it in parts.
"""

import argparse
import ast
import json
import os
import pathlib
import re
import struct
import subprocess
import sys
import tempfile
import threading
import time

HERE = pathlib.Path(__file__).resolve().parent
LOCUS = HERE.parent / "src" / "locus"
STEP_SCRIPT = HERE / "validate-locus-step.py"
CHECKS = ["suite", "step", "matrix", "wasm"]
# The weight of a test the last run didn't time: started early, so a new slow one is not last
UNKNOWN_SECONDS = 60.0
# A single test past this is hung (the longest takes 5 minutes on a free core)
TEST_TIMEOUT = 45 * 60
STEP_DIR = "step-out"
# How much of a failed compile's or a dead process's output is shown, its end
LOG_SHOWN = 20_000
# Client messages: query_test_metadata, run_test, exit; server's: test_metadata, test_results
EXIT, QUERY, RUN = 0, 4, 5
METADATA, RESULTS = 3, 4
PASS, FAIL, SKIP = 0, 1, 2


def step_filters():
    """The tests whose results the STEP check reads, as validate-locus-step.py lists them
    (read from its text: importing it needs the OpenCascade bindings)."""
    found = re.search(r"^FILTERS = (\[.*?\])", STEP_SCRIPT.read_text(), re.MULTILINE | re.DOTALL)
    return ast.literal_eval(found.group(1))


def default_jobs():
    """The workers when none are asked for: the cores less two, left for the compiles, the
    fuzz smoke run and whoever uses the machine; at least one."""
    return max(1, (os.cpu_count() or 1) - 2)


def jobs_of(text):
    """The workers `text` asks for (--jobs or KUPCAD_TEST_JOBS); empty or "auto", the default."""
    if text in (None, "", "auto"):
        return default_jobs()
    if not text.isdigit() or int(text) < 1:
        raise SystemExit(f"--jobs / KUPCAD_TEST_JOBS: a whole number from 1, or auto; not {text!r}")
    return int(text)


# The build's own flags for the locus module, and its options file, in its verbose output
BUILD_LINE = re.compile(
    r"-Mroot=src/check\.zig (.*?) --dep test_paths "
    r"-Mlocus=src/root\.zig -Mtest_paths=(\S+)"
)


class Died(Exception):
    pass


class Runner:
    """One live test process."""

    def __init__(self, suite, cwd, err_path):
        self.dir = cwd
        self.err_path = err_path
        self.err = open(err_path, "wb")
        self.p = subprocess.Popen(
            suite.cmd, cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.err
        )

    def send(self, tag, body=b""):
        try:
            self.p.stdin.write(struct.pack("<II", tag, len(body)) + body)
            self.p.stdin.flush()
        except OSError as e:
            raise Died(str(e)) from e

    def read(self, n):
        data = self.p.stdout.read(n)
        if len(data) != n:
            raise Died("the test process ended")
        return data

    def message(self):
        tag, size = struct.unpack("<II", self.read(8))
        return tag, self.read(size)

    def names(self):
        self.send(QUERY)
        while True:
            tag, body = self.message()
            if tag == METADATA:
                string_len, n = struct.unpack_from("<II", body)
                offsets = struct.unpack_from(f"<{n}I", body, 8)
                strings = body[8 + 8 * n :]
                assert len(strings) == string_len
                return [strings[o : strings.index(b"\0", o)].decode() for o in offsets]

    def run(self, index):
        """(status, log errors, leaks) of the test, its stderr's range."""
        start = os.path.getsize(self.err_path)
        timer = threading.Timer(TEST_TIMEOUT, self.p.kill)
        timer.start()
        try:
            self.send(RUN, struct.pack("<I", index))
            while True:
                tag, body = self.message()
                if tag == RESULTS:
                    got, flags = struct.unpack("<IQ", body)
                    if got != index:
                        raise Died(f"answered for test {got}, asked {index}")
                    return flags & 3, (flags >> 3) & 0x3FFFFFFF, flags >> 33, self.tail(start)
        finally:
            timer.cancel()

    def tail(self, start):
        with open(self.err_path, "rb") as f:
            f.seek(start)
            return f.read().decode(errors="replace")

    def close(self):
        try:
            self.send(EXIT)
            self.p.stdin.close()
        except (Died, OSError):
            pass
        code = self.p.wait()
        self.err.close()
        return code


class Suite:
    def __init__(self, name, options, filters=(), step=False):
        self.name, self.options = name, options
        self.filters, self.step = filters, step
        self.names, self.results, self.cmd, self.error = [], {}, None, None
        self.files = {}  # test index -> [(directory, manifest line)]


class Pool:
    def __init__(self, work, jobs, times):
        self.work, self.jobs, self.times = work, jobs, times
        self.cv = threading.Condition()
        self.queue = []  # (seconds, suite, index), the longest last
        self.compiling = 0
        self.t0 = time.time()

    def note(self, text):
        print(f"[{(time.time() - self.t0) / 60:5.1f} min] {text}", file=sys.stderr, flush=True)

    def sh(self, args, log):
        with open(self.work / log, "ab") as f:
            f.write((" ".join(map(str, args)) + "\n").encode())
            f.flush()
            return subprocess.run(args, cwd=LOCUS, stdout=f, stderr=f).returncode

    def compile(self, s):
        """The options file as the build writes it, then the test binary it would build."""
        log = f"compile-{s.name}.log"
        try:
            args = ["zig", "build", "check", "--verbose", *s.options]
            r = subprocess.run(args, cwd=LOCUS, capture_output=True, text=True)
            (self.work / log).write_text(r.stdout + r.stderr)
            found = set(BUILD_LINE.findall(r.stdout + r.stderr))
            if r.returncode or len(found) != 1:
                raise RuntimeError(f"zig build check exit {r.returncode}, flags {found}")
            flags, options = found.pop()
            binary = self.work / (f"{s.name}.wasm" if s.name == "wasm" else s.name)
            args = ["zig", "test", "--test-no-exec", *flags.split()]
            for f in s.filters:
                args += ["--test-filter", f]
            args += ["--dep", "test_paths", "-Mroot=src/root.zig", f"-Mtest_paths={options}"]
            args += ["--cache-dir", ".zig-cache", f"-femit-bin={binary}"]
            if self.sh(args, log):
                raise RuntimeError("the compile failed")
            if s.name == "wasm":
                native = self.work / "wasm.cwasm"
                if self.sh(["wasmtime", "compile", "-o", native, binary], log):
                    raise RuntimeError("wasmtime compile failed")
                s.cmd = ["wasmtime", "run", "--allow-precompiled", str(native), "--listen=-"]
            else:
                seed = f"--seed={int(time.time()) & 0xFFFFFFFF:#x}"
                s.cmd = [str(binary), "--listen=-", "--cache-dir=./.zig-cache", seed]
            r = Runner(s, LOCUS, self.work / f"names-{s.name}.err")
            s.names = r.names()
            r.close()
            for f in s.filters:
                if not any(f in n for n in s.names):
                    raise RuntimeError(f"no test's name holds {f!r}")
            self.note(f"{s.name}: compiled, {len(s.names)} tests")
        except Exception as e:  # the check's line says it, the other suites go on
            s.error = f"{type(e).__name__}: {e}"
            if (self.work / log).exists():
                print((self.work / log).read_text()[-LOG_SHOWN:], end="")
            self.note(f"{s.name}: {s.error}")
        with self.cv:
            known = self.times.get(s.name, {})
            self.queue += [(known.get(n, UNKNOWN_SECONDS), s, i) for i, n in enumerate(s.names)]
            self.queue.sort(key=lambda q: q[0])
            self.compiling -= 1
            self.cv.notify_all()

    def worker(self, w):
        live, made = {}, 0
        while True:
            with self.cv:
                while not self.queue and self.compiling:
                    self.cv.wait()
                if not self.queue:
                    break
                _, s, i = self.queue.pop()
            started = time.time()
            try:
                if s.name not in live:
                    made += 1
                    cwd = LOCUS
                    if s.step:
                        cwd = self.work / f"step-{w}-{made}"
                        cwd.mkdir()
                    live[s.name] = [Runner(s, cwd, self.work / f"{s.name}-{w}-{made}.err"), 0]
                r = live[s.name]
                status, errors, leaks, text = r[0].run(i)
                if s.step:
                    manifest = r[0].dir / STEP_DIR / "manifest.txt"
                    if manifest.exists():
                        lines = manifest.read_text().splitlines()
                        s.files[i] = [(manifest.parent, line) for line in lines[r[1] :]]
                        r[1] = len(lines)
            except (Died, OSError) as e:
                r = live.pop(s.name, None)
                code = None
                text = ""
                if r:
                    r[0].p.kill()
                    code = r[0].p.wait()
                    r[0].err.close()
                    text = r[0].tail(max(0, os.path.getsize(r[0].err_path) - LOG_SHOWN))
                status, errors, leaks, text = FAIL, 0, 0, f"{text}\nDIED: {e}, exit {code}\n"
            ended = time.time()
            with self.cv:
                if i in s.results:
                    s.error = f"test {i} ran twice"
                s.results[i] = (status, errors, leaks, ended - started, text)
                if len(s.results) == len(s.names):
                    self.note(f"{s.name}: all tests ran")
            if status == FAIL or errors or leaks:
                self.note(f"{s.name}: RED {s.names[i]}")
        for r, _ in live.values():
            r.close()

    def run(self, suites):
        self.compiling = len(suites)
        threads = [threading.Thread(target=self.compile, args=(s,)) for s in suites]
        threads += [threading.Thread(target=self.worker, args=(w,)) for w in range(self.jobs)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()

    def judge(self, s):
        """(exit, passed, skipped, failed, note); the suite's log in test order."""
        bad = {i for i, r in s.results.items() if r[0] == FAIL or r[1] or r[2]}
        skipped = sum(r[0] == SKIP for i, r in s.results.items() if i not in bad)
        passed = len(s.results) - len(bad) - skipped
        note = ""
        if s.error:
            note = f", {s.error}"
        elif not s.names or sorted(s.results) != list(range(len(s.names))):
            note = f", ran {len(s.results)} of {len(s.names)} tests"
        with open(self.work / f"{s.name}.log", "w") as f:
            for i in sorted(s.results):
                status, errors, leaks, seconds, text = s.results[i]
                mark = "FAIL" if i in bad else ("skip" if status == SKIP else "pass")
                f.write(text if not text or text.endswith("\n") else text + "\n")
                counts = f"{errors} errors logged, {leaks} leaks"
                f.write(f"test {mark} {seconds:.1f} s, {counts}: {s.names[i]}\n")
        for i in sorted(bad):
            status, errors, leaks, _, text = s.results[i]
            print(f"{text}{s.name}: FAILED {s.names[i]} ({errors} errors logged, {leaks} leaks)")
        code = 1 if bad or note else 0
        if code == 0:
            self.times[s.name] = {n: round(s.results[i][3], 2) for i, n in enumerate(s.names)}
        return code, passed, skipped, len(bad), note

    def read_back(self, s):
        """The STEP check over the files the suite's tests wrote."""
        filters = step_filters()
        files = []
        for i, name in enumerate(s.names):
            if any(f in name for f in filters):
                files += s.files.get(i, [])
        # The largest first, dealt round, so the parts take about equal time
        files.sort(key=lambda f: -(f[0] / f[1].split(" ", 1)[0]).stat().st_size)
        parts = []
        for k in range(self.jobs):
            d = self.work / f"part-{k}"
            d.mkdir()
            lines = []
            for n, (source, line) in enumerate(files[k :: self.jobs]):
                name, rest = line.split(" ", 1)
                os.link(source / name, d / f"{n:05d}.step")
                lines.append(f"{n:05d}.step {rest} [{source.parent.name}/{name}]")
            (d / "manifest.txt").write_text("\n".join(lines) + "\n" if lines else "")
            parts.append(d)
        running = []
        for d in parts:
            log = open(d / "read.log", "w")
            args = [sys.executable, str(STEP_SCRIPT), str(d)]
            running.append((d, log, subprocess.Popen(args, stdout=log, stderr=log)))
        code = 0 if files else 1
        sound = total = 0
        with open(self.work / "step.log", "w") as whole:
            for d, log, p in running:
                if p.wait():
                    code = 1
                log.close()
                text = (d / "read.log").read_text()
                whole.write(text)
                if "problems" in text or p.returncode:
                    print(text, end="")
                m = re.search(r"^(\d+) of (\d+) results read back sound$", text, re.MULTILINE)
                if m:
                    sound, total = sound + int(m.group(1)), total + int(m.group(2))
        if total != len(files) or sound != total:
            code = 1
        return code, f"{sound} of {len(files)} results read back sound"


def options():
    parser = argparse.ArgumentParser(description="Locus's whole check, in parallel")
    parser.add_argument("--jobs", default=os.environ.get("KUPCAD_TEST_JOBS"))
    parser.add_argument("--only", default=",".join(CHECKS))
    parser.add_argument("--wasm-optimize", default="fast", choices=["debug", "safe", "fast"])
    parser.add_argument("--out", type=pathlib.Path)
    parser.add_argument("--times", type=pathlib.Path, default=LOCUS / ".zig-cache/pool-times.json")
    given = parser.parse_args()
    given.jobs = jobs_of(given.jobs)
    given.only = given.only.split(",")
    unknown = [c for c in given.only if c not in CHECKS]
    if unknown:
        parser.error(f"--only: {', '.join(unknown)}: not one of {', '.join(CHECKS)}")
    return given


def check(given, work):
    """Runs the checks asked for, their logs in `work`; 0 when every one is green."""
    times = json.loads(given.times.read_text()) if given.times.exists() else {}
    pool = Pool(work, given.jobs, times)
    pool.note(f"{given.jobs} workers on {os.cpu_count()} cores")
    step = "step" in given.only
    suites = []
    if step or "suite" in given.only:
        corpus = [f"-Dstep-corpus={STEP_DIR}"] if step else []
        # The STEP check alone runs the tests that write its files, as its script does
        filters = () if "suite" in given.only else step_filters()
        suites.append(Suite("suite", corpus, filters=filters, step=step))
    if "matrix" in given.only:
        full = ["-Doptimize=ReleaseSafe", "-Dedge-matrix=true"]
        suites.append(Suite("matrix", full, filters=("edge matrix",)))
    if "wasm" in given.only:
        suites.append(Suite("wasm", ["-Dtarget=wasm32-wasi", f"-Doptimize={given.wasm_optimize}"]))
    pool.run(suites)
    red = 0
    for s in suites:
        code, passed, skipped, failed, note = pool.judge(s)
        counts = f"{passed} pass, {skipped} skip, {failed} fail"
        print(f"{s.name} exit {code}: {counts}{note}", flush=True)
        red = red or code
        if s.step:
            code, text = pool.read_back(s) if code == 0 else (1, "not read: the suite is red")
            print(f"step exit {code}: {text}", flush=True)
            red = red or code
    if "suite" in given.only:
        code = pool.sh(["zig", "build", "test-probe", "--summary", "all"], "probe.log")
        if code:
            print((work / "probe.log").read_text()[-LOG_SHOWN:], end="")
        print(f"probe exit {code}", flush=True)
        red = red or code
    # Written whole, then renamed: another run may be reading it
    given.times.parent.mkdir(parents=True, exist_ok=True)
    whole = given.times.with_suffix(f".{os.getpid()}")
    whole.write_text(json.dumps(pool.times, indent=0, sort_keys=True))
    whole.replace(given.times)
    return red


def main():
    given = options()
    if given.out:
        given.out.mkdir(parents=True)
        return check(given, given.out.resolve())
    with tempfile.TemporaryDirectory(prefix="locus-pool-") as tmp:
        return check(given, pathlib.Path(tmp).resolve())


if __name__ == "__main__":
    sys.exit(main())
