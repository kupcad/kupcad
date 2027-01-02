"""Whether the tests would notice if a line of the language broke: locus-conditions.py's sweep over
the core but Locus (the front end, the compiler, the VM, the standard library, the debugger, the
linter, the CLI). One at a time it forces every `if` true and false, takes every part out of an
`and` or an `or`, takes out a statement, and turns `<`, `<=`, `>`, `>=` the other way where the two
sides are equal; some test must fail. Run it before a change of the language lands. From the
repository root:

    python3 core/scripts/lang-mutants.py run --since origin/main --out FOLDER
    python3 core/scripts/lang-mutants.py run --since HEAD~5 --file 'compiler/*' --out FOLDER
    python3 core/scripts/lang-mutants.py report FOLDER

Only the lines committed after --since are asked. The tests are the core's own (root.zig's): what
only the language server's (main.zig's) see, or those that start the built `kupcad`, is `unseen`.

Read what survives: it is a rule no test holds (write the test), or a change no one could see (a
shortcut that only saves time, a check of what is always so). It gates nothing for that reason.
"""

import importlib.util
import pathlib
import re
import sys
import typing

HERE = pathlib.Path(__file__).resolve().parent


def script(name: str) -> typing.Any:
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), HERE / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


conditions = script("locus-conditions")
mutants = conditions.mutants
Site = conditions.Site

# What a statement that is taken out starts with: none that declares, leaves or branches. An
# assert is no rule of its own, and what is printed for a developer none of the language
STATEMENT = re.compile(
    r"(?<=[;{}])\s*(?!(?:const|var|return|defer|errdefer|break|continue|if|while|for|switch|else|"
    r"comptime|inline|unreachable|pub|fn|test|nosuspend|suspend|resume|asm)\b|_\s*=|assert\(|"
    r"std\.debug\.|@)[A-Za-z_]"
)
BOUNDARY = re.compile(r"(?<=\s)(?:<=|>=|<|>)(?=\s)")
# A side of a comparison read twice: nothing is called for it
PLAIN = re.compile(r"[\w.?\[\]*+\- ]+")


class Language(conditions.Package):
    root = HERE.parent
    # Built on their own, apart from the module the mutants are in, or helpers of the tests
    skipped = frozenset(
        {"capi.zig", "main.zig", "root.zig", "wasm.zig", "test_support.zig", "test_terminal.zig"}
        | {"cli/dap_stream.zig", "cli/dap_stream_check.zig", "cli/hard_stop.zig"}
        | {"cli/dap_test_client.zig", "cli/dap_transcripts.zig", "debug/debug_pair.zig"}
        | {"debug/test_pause.zig", "frontend/fuzz_program.zig", "tools/lint/testing.zig"}
    )
    build_step = mutants.BUILD_STEP.replace("(tests,", "(mod_tests,")

    def paths(self) -> list[str]:
        return [p for p in super().paths() if not p.startswith("locus/")]

    def sites(self, path: str, text: str) -> list[typing.Any]:
        found = super().sites(path, text)
        m = mutants.mask(text)
        bodies = [(a, b) for _, a, b in mutants.functions(m)]

        def add(start: int, end: int, what: str) -> None:
            if any(a < start and end < b for a, b in bodies):
                line = text.count("\n", 0, start) + 1
                shown = " ".join(text[start:end].split())[:120]
                found.append(Site(path, start, end, line, (what == "boundary",), what, shown))

        for x in STATEMENT.finditer(m):
            start = x.end() - 1
            end = statement_end(m, start)
            if end is not None:
                add(start, end, "statement")
        for x in BOUNDARY.finditer(m):
            start = conditions.left_end(m, x.start())
            end = conditions.right_end(m, x.end() + 1)
            sides = m[start : x.start()], m[x.end() : end]
            if all(PLAIN.fullmatch(side) for side in sides):
                add(start, end, "boundary")
        return sorted(found, key=lambda s: (s.start, -s.end))

    def wrap(self, site: typing.Any, first: int) -> tuple[str, str]:
        if site.what == "statement":
            return f"if (__m.set({first}, false, true)) ", ""
        if site.what == "boundary":
            equal = BOUNDARY.sub("==", site.text, count=1)
            return "((", f") != ({equal} and __m.set({first}, true, false)))"
        return super().wrap(site, first)

    def copy(self, work: pathlib.Path) -> pathlib.Path:
        """The sources and the build's own files copied, all else linked: the vendored libraries
        are large, and the tests read the examples beside the core."""
        core = work / "core"
        if not core.exists():
            core.mkdir(parents=True)
            for one in self.root.iterdir():
                if one.name in (".zig-cache", "zig-out"):
                    continue
                if one.name == "src":
                    conditions.shutil.copytree(one, core / one.name)
                elif one.name == "build.zig":
                    conditions.shutil.copy(one, core / one.name)
                else:
                    (core / one.name).symlink_to(one)
            for one in self.root.parent.iterdir():
                if one.name not in ("core", ".git"):
                    (work / one.name).symlink_to(one)
            self.add_step(core)
        return core


def statement_end(m: str, start: int) -> int | None:
    """Where the call or the assignment that starts at `start` ends, its `;` aside; None for
    anything else."""
    i = start
    while i < len(m) and m[i] != ";":
        if m[i] in "([{":
            i = mutants.close_paren(m, i)
            continue
        if m[i] in ")]},:":
            return None
        i += 1
    text = m[start:i]
    assigns = re.search(r"(?<![=<>!])=(?![=>])", text)
    return i if assigns or text.rstrip().endswith(")") else None


if __name__ == "__main__":
    conditions.main(Language(), __doc__)
