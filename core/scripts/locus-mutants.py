"""A mutation sweep of Locus's rounding-band and tie sites (M4's closing check; the brepkit
research, booleans idea 1): every D27 band use and every tie the kernel decides by, each
mutated a few ways one at a time, judged by the integration families, not the unit tests.

The sites (`list`): each `canonical.Comparison` made (its band dropped, doubled, halved),
each verdict read (`canonical.verdict`, a `Tally`'s, a weld's `decide`: at the tolerance
taken as the same, as apart, or as the exact side), each paves' decision
(`incidence.Decider` calls: those three and the band dropped, doubled, halved),
`canonical.either`/`both` (the other one, either operand alone), `sameToRounding` and
`tieToRounding` or `sinesTie` (exact, band doubled, halved, the answer negated), `roundingAt`,
`largestBand`, `Decider.band()` and a comparison's band read whole (dropped, doubled,
halved), and the listed branches (`BRANCHES`: `TieFace`'s, the weld set's zone tests,
the overlay's order about a vertex: negated, or their bound scaled).

How a run goes: the Locus package is copied, every site in scope rewritten at once into a
mutant schema (`__m.site(...)`, src/mutant.zig, which reads `LOCUS_MUTANT` to pick the one
mutant live), and one ReleaseSafe test binary built with the judging filters (`JUDGES`,
the edge matrix full). A first run with no mutant live traces which sites the judging
tests reach and which mutants would change a value there (infect); a mutant that changes
nothing on any judging test's path survives without being run (it cannot change an
outcome there). Each infecting mutant is then run (`--jobs` at once, one process each):
killed when a judging test fails or the process crashes (the first failing test is
recorded), survived when all pass, timeout past `--timeout-factor` times the clean run.

Scoped runs: `--file boolean/pave.zig` (repeatable, a path under src/ or a glob),
`--site <id or substring>` (repeatable), `--kind tie`, `--in-diff <rev>` (the sites on
lines a `git diff <rev>` touches, as brepkit's `--in-diff`). For example, from the
repository root:

    python3 core/scripts/locus-mutants.py list --file boolean/pave.zig
    python3 core/scripts/locus-mutants.py run --in-diff origin/main --jobs 8 --out m.json
    python3 core/scripts/locus-mutants.py report m.json > mutation.md

Zig 0.17 on the PATH (or `--zig`); no Python package beyond the standard library.
"""

import argparse
import concurrent.futures
import fnmatch
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time

HERE = pathlib.Path(__file__).resolve().parent
LOCUS = HERE.parent / "src" / "locus"

# The judging tests (test-name filters): the edge matrix's families (full, `-Dedge-matrix`),
# the fuzz finds' replays and the replay files, the ties, band, degeneracy and coverage
# tests, the overlay and offset families
JUDGES = [
    "edge matrix",
    "Fuzz finds",
    "Fuzz solids",
    "Fuzz overlay",
    "ties:",
    "band:",
    "degeneracy:",
    "coverage:",
    "overlay",
    "offset",
]

# The mutants of each kind of site, in the order of their ids from the site's base
VARIANTS = {
    "comparison": ["band dropped (exact)", "band doubled", "band halved"],
    "verdict": ["at the tolerance read as the same", "read as apart", "read by the exact side"],
    "decider": [
        "at the tolerance read as the same",
        "read as apart",
        "read by the exact side",
        "band dropped (exact)",
        "band doubled",
        "band halved",
    ],
    "connective": ["the other connective", "left operand alone", "right operand alone"],
    "tie": ["exact (no band)", "band doubled", "band halved", "negated"],
    "same_to_rounding": ["exact (no band)", "band doubled", "band halved", "negated"],
    "band": ["dropped (0)", "doubled", "halved"],
    "flip": ["negated"],
    "reach": ["doubled", "halved"],
}

# The branches no call names: (file under src/, function, snippet, kind, note). The snippet
# is unique in the function (or `#n` picks its n-th occurrence, from 1); `«»` marks the
# part mutated inside it when that is not all of it.
BRANCHES = [
    # TieFace: the tie rule's steps (D28's one tie rule of the boolean)
    ("intersect/planar_faces.zig", "aheadAlong", "hx > hy", "flip", "the inner plane wins"),
    ("intersect/planar_faces.zig", "aheadAlong", "x.zone < y.zone", "flip", "finer zone wins"),
    ("intersect/planar_faces.zig", "beforeAlong", "x.operand < y.operand", "flip", "operand"),
    ("intersect/planar_faces.zig", "beforeAlong", "x.face < y.face", "flip", "lower face"),
    ("intersect/planar_faces.zig", "facing", "vec.dot(x.outward, way) > 0", "flip",
     "the normal facing the way"),
    ("intersect/planar_faces.zig", "wayOf", "way != null", "flip", "a second way is none"),
    ("boolean/pipeline.zig", "alike",
     "o.tieFace(x).aheadAlong(o.tieFace(y), o.way, o.at, o.paves.tol) == null", "flip",
     "told apart only by the operands' order"),
    # The weld set's zone tests
    ("spatial/weld_set.zig", "weld",
     "vec.distance(points[i], points[j]) < vec.distance(points[i], points[taken.?])", "flip",
     "the nearer fixed point takes it"),
    ("spatial/weld_set.zig", "weld", "«2 * radius»#1", "reach", "the search reach"),
    ("spatial/weld_set.zig", "components", "«2 * radius»#1", "reach", "the search reach"),
    ("spatial/weld_set.zig", "decide", "@min(c.band, «radius»)", "band", "the band's cap"),
    # readingOf: which way round two curves leave a vertex, and what it asks
    ("sketch/overlay.zig", "readingOf", "@abs(side) <= «(x.strays + y.strays)»", "band",
     "chords as near as their curves stray"),
    ("sketch/overlay.zig", "readingOf", "wayAt(v, x, y, near) != .same", "flip",
     "one way at the nearer distance"),
    ("sketch/overlay.zig", "readingOf", "@abs(side) > «band»", "band",
     "the samples' side to rounding"),
    ("sketch/overlay.zig", "readingOf", "@abs(side) > «@max(zone, x.strays + y.strays)»", "band",
     "parted by the zone"),
    ("sketch/overlay.zig", "readingOf", "way == .same and wayAt(v, x, y, d) != .same", "flip",
     "turned apart farther along"),
    ("sketch/overlay.zig", "readingOf", "sameBits(x.end, y.end)", "flip", "a lens kept apart"),
    ("sketch/overlay.zig", "turnOf", "side > 0", "flip", "the side's sign"),
    ("sketch/overlay.zig", "wayAt", "along >= side#1", "flip", "leaving one way"),
    ("sketch/overlay.zig", "wayAt", "-along >= side", "flip", "leaving the opposite ways"),
    ("sketch/overlay.zig", "atOnePlace",
     "vec.dot2(vec.sub2(p, circle.c), vec.sub2(q, circle.c)) <= 0", "flip",
     "the circle's two sides"),
    ("sketch/overlay.zig", "turnsOff", "offCircle(circle, p) <= «zone»", "band",
     "an end on the shared circle"),
    ("sketch/overlay.zig", "turnsOff",
     "(predicates.inCircle(circle.c, circle.r, p) > 0) == circle.ccw", "flip",
     "the side it turns off to"),
    ("sketch/overlay.zig", "sideOf", "off <= «c.zone»", "band", "an end past the zone"),
    ("sketch/overlay.zig", "sideOf", "leftOf(v, c, p) > 0", "flip", "the end's side"),
    ("sketch/overlay.zig", "runsBeside", "«2 * c.zone»", "reach", "the ends' welding"),
    ("sketch/overlay.zig", "farSideDiffers", "(leftOf(v, y, x.end) < 0) != (side > 0)", "flip",
     "a loop's far side"),
    ("sketch/overlay.zig", "lessThan", "@backingInt(pi) < @backingInt(pj)", "flip",
     "the reference's two sides"),
    ("sketch/overlay.zig", "sortAbout", "again[(start + i) % again.len] != k", "flip",
     "the two readings' one order"),
]

# The API's own definitions in canonical.zig: the rule every site shares, not a site
API = {
    "roundingAt",
    "distance",
    "angle",
    "lineInPlane",
    "either",
    "both",
    "verdict",
    "add",
    "sameToRounding",
    "largestBand",
    "tieToRounding",
    "sinesTie",
}

DECIDER_METHODS = "within|onPlane|onCurve|onEdge|onEdgeOrLine|edgesMeet|merged"


def mask(text):
    """The text with comments and string literals blanked (same length): what the scan
    reads."""
    out = list(text)
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if text.startswith("//", i) or text.startswith("\\\\", i):
            j = text.find("\n", i)
            j = n if j < 0 else j
            for k in range(i, j):
                out[k] = " "
            i = j
        elif c == '"' or (c == "'" and i + 2 < n):
            q = c
            j = i + 1
            while j < n and text[j] != q and text[j] != "\n":
                j += 2 if text[j] == "\\" else 1
            for k in range(i + 1, min(j, n)):
                out[k] = " "
            i = j + 1
        else:
            i += 1
    return "".join(out)


def close_paren(m, open_at):
    """The index just past the bracket closing the one at `open_at`."""
    pairs = {"(": ")", "[": "]", "{": "}"}
    stack = []
    for i in range(open_at, len(m)):
        c = m[i]
        if c in pairs:
            stack.append(pairs[c])
        elif c in ")]}":
            if not stack or stack.pop() != c:
                raise ValueError(f"unbalanced at {i}")
            if not stack:
                return i + 1
    raise ValueError("unclosed")


def receiver_start(m, end):
    """Where the receiver chain ending at `end` (`self.p.decide`, `o.tieFace(x)`)
    starts."""
    i = end
    while i > 0:
        c = m[i - 1]
        if c.isalnum() or c in "_.":
            i -= 1
        elif c in ")]":
            depth = 0
            j = i - 1
            while j >= 0:
                if m[j] in ")]":
                    depth += 1
                elif m[j] in "([":
                    depth -= 1
                    if depth == 0:
                        break
                j -= 1
            i = j
        else:
            break
    return i


FN = re.compile(r"\bfn\s+(\w+)\s*\(")


def functions(m):
    """Each function's name and body span."""
    out = []
    for f in FN.finditer(m):
        at = close_paren(m, f.end() - 1)
        brace = m.find("{", at)
        semi = m.find(";", at)
        # An error set in the return type is no body
        while brace > 0 and re.search(r"\berror\s*$", m[at:brace]):
            brace = m.find("{", close_paren(m, brace))
        if brace < 0 or (0 <= semi < brace):
            continue
        out.append((f.group(1), brace, close_paren(m, brace)))
    return out


def enclosing(funcs, pos):
    best = None
    for name, a, b in funcs:
        if a <= pos < b and (best is None or a > best[1]):
            best = (name, a, b)
    return best


class Site:
    def __init__(self, path, text, kind, start, end, edits, note=""):
        self.path = path  # under src/
        self.kind = kind
        self.start = start
        self.end = end
        self.edits = edits  # (from, to, text, order) on the original file; ids filled later
        self.line = text.count("\n", 0, start) + 1
        self.col = start - (text.rfind("\n", 0, start) + 1) + 1
        self.snippet = " ".join(text[start:end].split())
        if len(self.snippet) > 90:
            self.snippet = self.snippet[:87] + "..."
        self.note = note
        self.func = ""
        self.direct = False  # a comparison read by a verdict alone
        self.id = ""
        self.index = 0
        self.base = 0

    @property
    def variants(self):
        return VARIANTS[self.kind]


def scan_file(path, text):
    m = mask(text)
    funcs = functions(m)
    sites = []
    in_canonical = path == "geometry/canonical.zig"

    def api_body(pos):
        f = enclosing(funcs, pos)
        return in_canonical and f is not None and f[0] in API

    def call_end(open_at):
        return close_paren(m, open_at)

    # Comparisons made, a band read whole
    for x in re.finditer(r"(?:\bcanonical\.)?\bComparison\.(distance|angle|lineInPlane)\(", m):
        if api_body(x.start()):
            continue
        end = call_end(x.end() - 1)
        tail = re.match(r"\.band\b(?!\s*=[^=])", m[end:])
        if tail:
            end += tail.end()
            sites.append(Site(path, text, "band", x.start(), end, [("wrap", x.start(), end)]))
        else:
            sites.append(Site(path, text, "comparison", x.start(), end,
                              [("wrap", x.start(), end)]))
    # Verdicts read
    for x in re.finditer(r"\bcanonical\.verdict\(", m):
        end = call_end(x.end() - 1)
        sites.append(Site(path, text, "verdict", x.start(), end, [("wrap", x.start(), end)]))
    for x in re.finditer(r"\.verdict\(\)", m):
        if api_body(x.start()):
            continue
        start = receiver_start(m, x.start())
        sites.append(Site(path, text, "verdict", start, x.end(), [("wrap", start, x.end())]))
    if path == "spatial/weld_set.zig":
        for x in re.finditer(r"(?<![.\w])decide\(", m):
            if m[max(0, x.start() - 3):x.start()] == "fn ":
                continue
            end = call_end(x.end() - 1)
            sites.append(Site(path, text, "verdict", x.start(), end, [("wrap", x.start(), end)]))
    # The paves' decisions
    for x in re.finditer(r"\bdecide\.(" + DECIDER_METHODS + r")\(", m):
        start = receiver_start(m, x.start() + len("decide"))
        end = call_end(x.end() - 1)
        dot = x.start() + len("decide")
        sites.append(Site(path, text, "decider", start, end, [
            ("head", start, start, ""),
            ("dec", dot, x.end(), x.group(1)),
            ("tail", end - 1, end, ""),
        ]))
    for x in re.finditer(r"\bdecide\.band\(\)", m):
        start = receiver_start(m, x.start() + len("decide"))
        sites.append(Site(path, text, "band", start, x.end(), [("wrap", start, x.end())]))
    # Kleene's either and both
    for x in re.finditer(r"\bcanonical\.(either|both)\(", m):
        end = call_end(x.end() - 1)
        sites.append(Site(path, text, "connective", x.start(), end,
                          [("call", x.start(), x.end(), "conn", x.group(1))]))
    # Ties and the placement's rounding
    for x in re.finditer(r"\bcanonical\.(tieToRounding|sinesTie|sameToRounding)\(", m):
        end = call_end(x.end() - 1)
        kind = "same_to_rounding" if x.group(1) == "sameToRounding" else "tie"
        name = {"tieToRounding": "tie", "sinesTie": "sines", "sameToRounding": "sameR"}[x.group(1)]
        sites.append(Site(path, text, kind, x.start(), end,
                          [("call", x.start(), x.end(), name, None)]))
    for x in re.finditer(r"(?:\bcanonical\.)?\b(roundingAt|largestBand)\(", m):
        if api_body(x.start()) or m[max(0, x.start() - 3):x.start()] == "fn ":
            continue
        if not in_canonical and not m[max(0, x.start() - 10):x.start()].endswith("canonical."):
            if not x.group(0).startswith("canonical."):
                continue
        end = call_end(x.end() - 1)
        sites.append(Site(path, text, "band", x.start(), end, [("wrap", x.start(), end)]))
    # The listed branches
    for file, fname, snippet, kind, note in BRANCHES:
        if file != path:
            continue
        occurrence = None
        if "#" in snippet:
            snippet, n = snippet.rsplit("#", 1)
            occurrence = int(n)
        plain = snippet.replace("«", "").replace("»", "")
        body = [f for f in funcs if f[0] == fname and plain in text[f[1]:f[2]]]
        if len(body) != 1:
            raise SystemExit(f"{file}: function {fname} found {len(body)} times")
        _, a, b = body[0]
        hits = [h.start() + a for h in re.finditer(re.escape(plain), text[a:b])]
        if len(hits) < (occurrence or 1) or (occurrence is None and len(hits) > 1):
            raise SystemExit(f"{file} {fname}: {plain!r} found {len(hits)} times")
        at = hits[(occurrence or 1) - 1]
        if "«" in snippet:
            lead = snippet.index("«")
            inner = snippet[lead + 1:snippet.index("»")]
            start, end = at + lead, at + lead + len(inner)
        else:
            start, end = at, at + len(plain)
        sites.append(Site(path, text, kind, start, end, [("wrap", start, end)], note))
    # Each site's function, and whether a comparison is read by a verdict alone. A site
    # outside any function is a container-level constant's value, known at compile time:
    # mutated where the constant is read instead
    verdict_spans = [(s.start, s.end) for s in sites if s.kind == "verdict"]
    adds = [(x.start(), call_end(x.end() - 1)) for x in re.finditer(r"\.add\(", m)]
    for s in sites:
        f = enclosing(funcs, s.start)
        s.func = f[0] if f else ""
        if f is None and s.kind == "band":
            line_start = m.rfind("\n", 0, s.start) + 1
            decl = re.match(r"(?:pub )?const (\w+)\b[^=]*=", m[line_start:])
            if not decl:
                continue
            name = decl.group(1)
            s.func = name
            decl_end = m.find(";", s.end)
            s.edits = [("wrap", u.start(), u.end())
                       for u in re.finditer(r"\b" + name + r"\b", m) if u.start() > decl_end]
        if s.kind == "comparison":
            s.direct = any(a < s.start and s.end <= b for a, b in verdict_spans + adds)
    return sites


def scan(src):
    sites = []
    for p in sorted(src.rglob("*.zig")):
        rel = p.relative_to(src).as_posix()
        if rel.endswith("_test.zig") or rel in {
            "test_moves.zig", "test_helpers.zig", "test_alloc.zig", "fuzz_test.zig",
            "mutant.zig", "construct/test_bodies.zig", "boolean/step_corpus.zig",
            "fixtures/malformed.zig",
        }:
            continue
        text = p.read_text()
        sites.extend(scan_file(rel, text))
    sites.sort(key=lambda s: (s.path, s.start, -s.end))
    seen = {}
    base = 0
    for i, s in enumerate(sites):
        key = f"{s.path}:{s.line}:{s.kind}"
        seen[key] = seen.get(key, 0) + 1
        s.id = key if seen[key] == 1 else f"{key}#{seen[key]}"
        s.index = i
        s.base = base
        base += len(s.variants)
    return sites


def diff_lines(rev, root):
    """The lines of each file under src/ a `git diff <rev>` touches (new side)."""
    out = subprocess.run(["git", "diff", "-U0", rev, "--", "."], cwd=root, check=True,
                         capture_output=True, text=True).stdout
    lines = {}
    current = None
    for line in out.splitlines():
        if line.startswith("+++ "):
            name = line[4:]
            current = None
            if name.startswith("b/") and "/src/locus/src/" in "/" + name[2:]:
                current = name[2:].split("src/locus/src/", 1)[1]
        elif line.startswith("@@") and current:
            h = re.match(r"@@ -\S+ \+(\d+)(?:,(\d+))? @@", line)
            a, n = int(h.group(1)), int(h.group(2) or 1)
            lines.setdefault(current, set()).update(range(a, a + max(n, 1)))
    return lines


def in_scope(sites, args, root):
    keep = sites
    if args.file:
        keep = [s for s in keep if any(fnmatch.fnmatch(s.path, f) or s.path == f
                                       for f in args.file)]
    if args.kind:
        keep = [s for s in keep if s.kind in args.kind]
    if args.site:
        keep = [s for s in keep if any(x == s.id or x in s.id for x in args.site)]
    if args.in_diff:
        lines = diff_lines(args.in_diff, root)
        keep = [s for s in keep if s.path in lines and any(
            ln in lines[s.path] for ln in range(s.line, s.line + s.snippet.count("\n") + 1))]
    return keep


RUNTIME = r"""//! Generated by core/scripts/locus-mutants.py into a copy of the package: the mutant
//! schema of a mutation sweep. `LOCUS_MUTANT=<id>` makes mutant <id> live (-1 or unset:
//! none); with `LOCUS_MUTANT_TRACE` set and none live, each site reached and each mutant
//! that would change a value is printed once (`@@reach`, `@@infect`).
const std = @import("std");
const canonical = @import("geometry/canonical.zig");
const Verdict = canonical.Verdict;
const Comparison = canonical.Comparison;
const Tolerance = @import("tolerance.zig").Tolerance;

const SITES = @SITES@;
const MUTANTS = @MUTANTS@;

var state: std.atomic.Value(i64) = .init(-2);
var tracing: std.atomic.Value(bool) = .init(false);
var reached: [SITES]std.atomic.Value(bool) = @splat(.init(false));
var infected: [MUTANTS]std.atomic.Value(bool) = @splat(.init(false));

fn active() i64 {
    const a = state.load(.acquire);
    if (a != -2) return a;
    const env = std.testing.environ;
    tracing.store(env.getPosix("LOCUS_MUTANT_TRACE") != null, .release);
    const v: i64 = if (env.getPosix("LOCUS_MUTANT")) |s| std.fmt.parseInt(i64, s, 10) catch -1 else -1;
    state.store(v, .release);
    return v;
}

/// The live mutant's index among the site's, or null.
fn live(comptime b: u32, comptime n: u32) ?u32 {
    const a = active();
    if (a < b or a >= b + n) return null;
    return @intCast(a - b);
}

fn trace(comptime s: u32) bool {
    if (active() != -1 or !tracing.load(.acquire)) return false;
    if (!reached[s].swap(true, .acq_rel)) std.debug.print("@@reach {d}\n", .{s});
    return true;
}

fn infect(comptime b: u32, k: u32) void {
    if (!infected[b + k].swap(true, .acq_rel)) std.debug.print("@@infect {d}\n", .{b + k});
}

fn same(a: anytype, b: @TypeOf(a)) bool {
    return std.meta.eql(a, b);
}

fn atAs(v: Verdict, k: u32) Verdict {
    return switch (v) {
        .at_tolerance => |c| switch (k) {
            0 => .same,
            1 => .apart,
            else => if (c.measured <= c.limit) .same else .apart,
        },
        else => v,
    };
}

fn cmpAs(c: Comparison, k: u32) Comparison {
    var m = c;
    m.band = switch (k) {
        0 => 0,
        1 => 2 * c.band,
        else => c.band / 2,
    };
    return m;
}

/// A comparison made: `direct`, read by a verdict alone (a change of its verdict is a
/// change); else any change of its band is.
pub fn comparison(comptime s: u32, comptime b: u32, comptime direct: bool, c: Comparison) Comparison {
    if (trace(s)) {
        for (0..3) |k| {
            const m = cmpAs(c, @intCast(k));
            const changed = if (direct) !same(canonical.verdict(&.{m}), canonical.verdict(&.{c})) else m.band != c.band;
            if (changed) infect(b, @intCast(k));
        }
        return c;
    }
    return if (live(b, 3)) |k| cmpAs(c, k) else c;
}

pub fn verdict(comptime s: u32, comptime b: u32, v: Verdict) Verdict {
    if (trace(s)) {
        for (0..3) |k| if (!same(atAs(v, @intCast(k)), v)) infect(b, @intCast(k));
        return v;
    }
    return if (live(b, 3)) |k| atAs(v, k) else v;
}

fn scaled(d: anytype, k: u32) @TypeOf(d) {
    var m = d;
    m.scale = switch (k) {
        0 => 0,
        1 => 2 * d.scale,
        else => d.scale / 2,
    };
    return m;
}

/// A paves' decision, `name` called on decider `d` with `args`.
pub fn decider(comptime s: u32, comptime b: u32, d: anytype, comptime name: []const u8, args: anytype) Verdict {
    const f = @field(@TypeOf(d), name);
    const v: Verdict = @call(.auto, f, .{d} ++ args);
    if (trace(s)) {
        for (0..3) |k| if (!same(atAs(v, @intCast(k)), v)) infect(b, @intCast(k));
        for (0..3) |k| if (!same(@as(Verdict, @call(.auto, f, .{scaled(d, @intCast(k))} ++ args)), v)) infect(b, @intCast(k + 3));
        return v;
    }
    const k = live(b, 6) orelse return v;
    if (k < 3) return atAs(v, k);
    return @call(.auto, f, .{scaled(d, k - 3)} ++ args);
}

fn connAs(comptime which: []const u8, x: Verdict, y: Verdict, k: u32) Verdict {
    const either = comptime std.mem.eql(u8, which, "either");
    return switch (k) {
        0 => if (either) canonical.both(x, y) else canonical.either(x, y),
        1 => x,
        else => y,
    };
}

pub fn conn(comptime s: u32, comptime b: u32, comptime which: []const u8, x: Verdict, y: Verdict) Verdict {
    const v = if (comptime std.mem.eql(u8, which, "either")) canonical.either(x, y) else canonical.both(x, y);
    if (trace(s)) {
        for (0..3) |k| if (!same(connAs(which, x, y, @intCast(k)), v)) infect(b, @intCast(k));
        return v;
    }
    return if (live(b, 3)) |k| connAs(which, x, y, k) else v;
}

fn within(x: f64, y: f64, band: f64, k: u32) bool {
    return switch (k) {
        0 => x == y,
        1 => @abs(x - y) <= 2 * band,
        2 => @abs(x - y) <= band / 2,
        else => !(@abs(x - y) <= band),
    };
}

pub fn tie(comptime s: u32, comptime b: u32, tol: Tolerance, x: f64, y: f64) bool {
    const v = canonical.tieToRounding(tol, x, y);
    const band = canonical.largestBand(tol);
    if (trace(s)) {
        for (0..4) |k| if (within(x, y, band, @intCast(k)) != v) infect(b, @intCast(k));
        return v;
    }
    return if (live(b, 4)) |k| within(x, y, band, k) else v;
}

pub fn sines(comptime s: u32, comptime b: u32, tol: Tolerance, x: f64, y: f64, span: f64) bool {
    return tie(s, b, tol, x * span, y * span);
}

pub fn sameR(comptime s: u32, comptime b: u32, x: f64, y: f64, scale: f64) bool {
    const v = canonical.sameToRounding(x, y, scale);
    const band = Comparison.distance(x, y, scale).band;
    if (trace(s)) {
        for (0..4) |k| if (within(x, y, band, @intCast(k)) != v) infect(b, @intCast(k));
        return v;
    }
    return if (live(b, 4)) |k| within(x, y, band, k) else v;
}

/// A band or a reach: `factors` of it.
pub fn scaledBy(comptime s: u32, comptime b: u32, comptime factors: []const f64, v: f64) f64 {
    if (trace(s)) {
        inline for (factors, 0..) |f, k| if (f * v != v) infect(b, k);
        return v;
    }
    const k = live(b, factors.len) orelse return v;
    inline for (factors, 0..) |f, i| if (i == k) return f * v;
    unreachable;
}

pub fn flip(comptime s: u32, comptime b: u32, c: bool) bool {
    if (trace(s)) {
        infect(b, 0);
        return c;
    }
    return if (live(b, 1) != null) !c else c;
}
"""


def rewrite(text, path, sites, depth):
    """`text` with `sites` rewritten into the schema; the import of the runtime appended.
    Returns the text and each site's first line in it."""
    edits = []  # (position, order, delete_to, text, site)
    for s in sites:
        sb = f"{s.index}, {s.base}"
        span = s.end - s.start
        for e in s.edits:
            op = e[0]
            if op == "wrap":
                _, a, b = e
                span = b - a
                if s.kind == "comparison":
                    head = f"__m.comparison({sb}, {'true' if s.direct else 'false'}, "
                elif s.kind == "verdict":
                    head = f"__m.verdict({sb}, "
                elif s.kind == "band":
                    head = f"__m.scaledBy({sb}, &.{{ 0, 2, 0.5 }}, "
                elif s.kind == "reach":
                    head = f"__m.scaledBy({sb}, &.{{ 2, 0.5 }}, "
                elif s.kind == "flip":
                    head = f"__m.flip({sb}, "
                else:
                    raise AssertionError(s.kind)
                edits.append((a, (1, -span), a, head, s))
                edits.append((b, (0, span), b, ")", s))
            elif op == "head":
                edits.append((e[1], (1, -span), e[1], f"__m.decider({sb}, ", s))
            elif op == "dec":
                edits.append((e[1], (2, 0), e[2], f', "{e[3]}", .{{ ', s))
            elif op == "tail":
                edits.append((e[1], (2, 0), e[2], " })", s))
            elif op == "call":
                _, a, b, name, which = e
                arg = f'"{which}", ' if which else ""
                edits.append((a, (2, 0), b, f"__m.{name}({sb}, {arg}", s))
    edits.sort(key=lambda x: (x[0], x[1]))
    out = []
    pos = 0
    first_line = {}
    for at, _, to, insert, s in edits:
        if at < pos:
            raise SystemExit(f"{path}: overlapping rewrites at {s.id}")
        out.append(text[pos:at])
        so_far = "".join(out)
        first_line.setdefault(s.id, so_far.count("\n") + 1)
        out.append(insert)
        pos = to
    out.append(text[pos:])
    out.append(f'\nconst __m = @import("{"../" * depth}mutant.zig");\n')
    return "".join(out), first_line


BUILD_STEP = """
    // Added by core/scripts/locus-mutants.py in its copy: the test binary installed
    const mutants_bin = b.addInstallArtifact(tests, .{});
    b.step("mutants-bin", "Install the test binary").dependOn(&mutants_bin.step);
"""


def prepare(work, sites, all_sites):
    """The package copied to `work`, the sites in scope rewritten. Returns the source map
    (file -> {site id: line})."""
    if work.exists():
        shutil.rmtree(work)
    shutil.copytree(LOCUS, work, ignore=shutil.ignore_patterns(".zig-cache", "zig-out"))
    build = (work / "build.zig").read_text()
    anchor = "    const test_step = b.step("
    assert anchor in build, "build.zig changed: the test step's line is gone"
    (work / "build.zig").write_text(build.replace(anchor, BUILD_STEP + anchor, 1))
    src = work / "src"
    by_file = {}
    for s in sites:
        by_file.setdefault(s.path, []).append(s)
    lines = {}
    for path, group in by_file.items():
        p = src / path
        text, first = rewrite(p.read_text(), path, group, path.count("/"))
        p.write_text(text)
        lines[path] = first
    runtime = RUNTIME.replace("@SITES@", str(max(1, len(all_sites))))
    runtime = runtime.replace("@MUTANTS@", str(max(1, sum(len(s.variants) for s in all_sites))))
    (src / "mutant.zig").write_text(runtime)
    return lines


def build(work, zig, judges, fast_matrix):
    cmd = [zig, "build", "mutants-bin", "-Doptimize=ReleaseSafe", "--prefix", str(work / "out")]
    if not fast_matrix:
        cmd.append("-Dedge-matrix=true")
    cmd += [f"-Dtest-filter={j}" for j in judges]
    r = subprocess.run(cmd, cwd=work, capture_output=True, text=True)
    return r.returncode == 0, r.stderr


TEST = re.compile(r"^\d+/\d+ (?:[\w.]+?\.test\.)?(.*?)\.\.\.")
FAILED = re.compile(r"(?:^|\.\.\.)FAIL \(")
REACH = re.compile(r"@@reach (\d+)")
INFECT = re.compile(r"@@infect (\d+)")


def run_binary(binary, mutant, timeout, trace=False, ignore=frozenset()):
    """Runs the judging tests with `mutant` live; stops at the first failure of a test not
    in `ignore` (those that fail with no mutant live: with the whole suite as judge, the
    source rules that read the schema's own files). Returns (fate, detail, seconds, output:
    all of it when tracing, else its tail, and the tests that failed)."""
    env = dict(os.environ, LOCUS_MUTANT=str(mutant))
    if trace:
        env["LOCUS_MUTANT_TRACE"] = "1"
    start = time.monotonic()
    proc = subprocess.Popen([str(binary)], env=env, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, errors="replace",
                            cwd=binary.parent)
    lines = []
    current = "?"
    failed = None
    failures = []
    timer = threading.Timer(timeout, proc.kill) if timeout else None
    if timer:
        timer.start()
    try:
        for line in proc.stdout:
            lines.append(line)
            if not trace and len(lines) > 400:
                del lines[:200]
            t = TEST.match(line)
            if t:
                current = t.group(1)
            if FAILED.search(line):
                failures.append(current)
                if current in ignore:
                    continue
                failed = current
                if not trace:
                    proc.kill()
                    break
        proc.wait()
    finally:
        if timer:
            timer.cancel()
    seconds = time.monotonic() - start
    out = "".join(lines)
    if failed:
        return "killed", failed, seconds, (out, failures)
    if timeout and seconds >= timeout:
        return "timeout", f"in {current}", seconds, (out, failures)
    if proc.returncode != 0 and not (failures and all(f in ignore for f in failures)
                                     and "passed;" in out):
        return "killed", f"crash in {current}", seconds, (out, failures)
    return "survived", "", seconds, (out, failures)


def cmd_list(args):
    sites = in_scope(scan(LOCUS / "src"), args, LOCUS)
    for s in sites:
        print(f"{s.id}\t{s.func}\t{len(s.variants)}\t{s.snippet}")
    print(f"{len(sites)} sites, {sum(len(s.variants) for s in sites)} mutants", file=sys.stderr)


def cmd_run(args):
    all_sites = scan(LOCUS / "src")
    sites = in_scope(all_sites, args, LOCUS)
    wanted = None
    if args.survivors_of:
        before = json.loads(pathlib.Path(args.survivors_of).read_text())["results"]
        wanted = {(r["site"], r["variant"]) for r in before if r["fate"] == "survived"}
        sites = [s for s in sites if any((s.id, v) in wanted for v in s.variants)]
    if not sites:
        raise SystemExit("no site in scope")
    print(f"{len(sites)} sites, {sum(len(s.variants) for s in sites)} mutants in scope",
          file=sys.stderr)
    work = pathlib.Path(args.work or tempfile.mkdtemp(prefix="locus-mutants-"))
    excluded = {}
    t0 = time.monotonic()
    while True:
        live_sites = [s for s in sites if s.id not in excluded]
        lines = prepare(work, live_sites, all_sites)
        ok, err = build(work, args.zig, args.judge or JUDGES, args.fast_matrix)
        if ok:
            break
        # A site the schema cannot take (a comptime one): left out, said so
        bad = set()
        for f, ln in re.findall(r"src/([\w/]+\.zig):(\d+):\d+: (?:error|note: called at comptime)", err):
            near = [(line, sid) for sid, line in lines.get(f, {}).items() if line <= int(ln)]
            if near:
                bad.add(max(near)[1])
        if not bad:
            sys.stderr.write(err)
            raise SystemExit("the schema does not build")
        for sid in bad:
            excluded[sid] = "not mutable (the schema does not compile there)"
        print(f"left out: {sorted(bad)}", file=sys.stderr)
    build_s = time.monotonic() - t0
    binary = work / "out" / "bin" / "test"
    print(f"built in {build_s:.0f} s; clean run with the trace", file=sys.stderr)
    fate, detail, clean_s, (out, clean_failures) = run_binary(binary, -1, None, trace=True)
    ignore = frozenset(clean_failures)
    if fate == "killed" and ignore and args.allow_clean_failures:
        print(f"failing with no mutant live, ignored: {sorted(ignore)}", file=sys.stderr)
    elif fate != "survived":
        sys.stderr.write(out[-4000:])
        raise SystemExit(f"the judging tests fail with no mutant live: {detail}")
    reached = {int(x) for x in REACH.findall(out)}
    infected = {int(x) for x in INFECT.findall(out)}
    timeout = max(60.0, args.timeout_factor * clean_s)
    print(f"clean run {clean_s:.0f} s; {len(reached)} sites reached; timeout {timeout:.0f} s",
          file=sys.stderr)
    results = {}
    todo = []
    for s in live_sites:
        for k, name in enumerate(s.variants):
            mid = s.base + k
            if wanted is not None and (s.id, name) not in wanted:
                continue
            r = {"site": s.id, "variant": name, "id": mid}
            if s.index not in reached:
                r.update(fate="survived", detail="not reached by the judging tests")
            elif mid not in infected:
                r.update(fate="survived", detail="changes no value on the judging tests' paths")
            else:
                todo.append(mid)
                continue
            results[mid] = r
    names = {s.base + k: (s.id, n) for s in live_sites for k, n in enumerate(s.variants)}
    print(f"{len(todo)} mutants to run, {args.jobs} at once", file=sys.stderr)
    done = 0
    lock = threading.Lock()

    def one(mid):
        nonlocal done
        fate, detail, secs, _ = run_binary(binary, mid, timeout, ignore=ignore)
        with lock:
            done += 1
            sid, variant = names[mid]
            print(f"[{done}/{len(todo)}] {sid} {variant}: {fate} {detail} ({secs:.0f} s)",
                  file=sys.stderr, flush=True)
        return mid, {"site": sid, "variant": variant, "id": mid, "fate": fate,
                     "detail": detail, "seconds": round(secs, 1)}

    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        for mid, r in pool.map(one, todo):
            results[mid] = r
            if args.out:
                save(args, all_sites, live_sites, excluded, results, build_s, clean_s, t0)
    save(args, all_sites, live_sites, excluded, results, build_s, clean_s, t0)
    if not args.keep:
        shutil.rmtree(work, ignore_errors=True)
    counts = {}
    for r in results.values():
        counts[r["fate"]] = counts.get(r["fate"], 0) + 1
    print(f"done in {time.monotonic() - t0:.0f} s: {counts}", file=sys.stderr)


def save(args, all_sites, sites, excluded, results, build_s, clean_s, t0):
    if not args.out:
        return
    data = {
        "judges": args.judge or JUDGES,
        "edge_matrix_full": not args.fast_matrix,
        "build_seconds": round(build_s),
        "clean_seconds": round(clean_s),
        "elapsed_seconds": round(time.monotonic() - t0),
        "sites": [{"id": s.id, "path": s.path, "line": s.line, "func": s.func, "kind": s.kind,
                   "snippet": s.snippet, "note": s.note, "base": s.base}
                  for s in sites],
        "excluded": excluded,
        "results": [results[k] for k in sorted(results)],
    }
    tmp = pathlib.Path(args.out).with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=1))
    tmp.replace(args.out)


def cmd_report(args):
    data = json.loads(pathlib.Path(args.results).read_text())
    by_site = {}
    for r in data["results"]:
        by_site.setdefault(r["site"], []).append(r)
    counts = {}
    for r in data["results"]:
        counts[r["fate"]] = counts.get(r["fate"], 0) + 1
    ran = [r for r in data["results"] if "seconds" in r]
    print("| sites | mutants | killed | survived | timeout |")
    print("|---|---|---|---|---|")
    print(f"| {len(data['sites'])} | {len(data['results'])} | {counts.get('killed', 0)} "
          f"| {counts.get('survived', 0)} | {counts.get('timeout', 0)} |")
    print()
    print(f"Build {data['build_seconds']} s, clean run {data['clean_seconds']} s, "
          f"{len(ran)} mutants run, {data['elapsed_seconds']} s in all.")
    print()
    for s in data["sites"]:
        rs = by_site.get(s["id"], [])
        if not rs:
            continue
        print(f"- `{s['id']}` ({s['kind']}, `{s['func']}`): `{s['snippet']}`")
        for r in rs:
            detail = f": {r['detail']}" if r.get("detail") else ""
            print(f"  - {r['variant']}: **{r['fate']}**{detail}")
    for sid, why in data["excluded"].items():
        print(f"- `{sid}`: {why}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0],
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="command", required=True)
    for name in ("list", "run"):
        p = sub.add_parser(name)
        p.add_argument("--file", action="append", help="a file under src/ (or a glob)")
        p.add_argument("--site", action="append", help="a site id, or part of one")
        p.add_argument("--kind", action="append", choices=sorted(VARIANTS))
        p.add_argument("--in-diff", metavar="REV", help="the sites a `git diff REV` touches")
        if name == "run":
            p.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 2) // 2))
            p.add_argument("--out", help="the results file (JSON), written as they come")
            p.add_argument("--work", help="where the package is copied (default: a temp dir)")
            p.add_argument("--keep", action="store_true", help="keep the copy")
            p.add_argument("--judge", action="append", help="a judging filter (default: JUDGES)")
            p.add_argument("--fast-matrix", action="store_true",
                           help="the edge matrix's fast tier, not the full one")
            p.add_argument("--timeout-factor", type=float, default=3.0)
            p.add_argument("--zig", default="zig")
            p.add_argument("--allow-clean-failures", action="store_true",
                           help="ignore tests failing with no mutant live (the whole suite"
                           " as judge: the source rules read the schema's files)")
            p.add_argument("--survivors-of", metavar="RESULTS",
                           help="only the mutants that survived in an earlier run's results")
    r = sub.add_parser("report")
    r.add_argument("results")
    args = ap.parse_args()
    {"list": cmd_list, "run": cmd_run, "report": cmd_report}[args.command](args)


if __name__ == "__main__":
    main()
