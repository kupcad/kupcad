//! Locus as a Zig package: the `locus` module (src/root.zig), and `zig build test` over its
//! own tests, standalone. KupCAD's core/build.zig consumes it as a path dependency
//! (`b.dependency("locus", ...)`) and runs the same tests in its `test` step; extracting the
//! package to a repository of its own needs no change here (docs/architecture.md §4).

const std = @import("std");

/// The most a `-Dfuzz-replay` file may hold: replay lines of a few thousand draws each.
const MAX_REPLAY_BYTES = 16 << 20;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const module = b.addModule("locus", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // What the tests read from the build (`TestPaths`), set by the options
    const locus_dir = b.root.root_dir.handle.realPathFileAlloc(b.graph.io, if (b.root.sub_path.len > 0) b.root.sub_path else ".", b.allocator) catch @panic("the build root has no real path");
    const edge_matrix_bless = b.option(bool, "edge-matrix-bless", "Rewrite the edge-case matrix's outcome file (src/fixtures/edge_matrix.txt) from a full run") orelse false;
    const replay_path = b.option([]const u8, "fuzz-replay", "A file of fuzz finds' `replay:` lines for the replay test to run");
    const test_paths = addTestPaths(b, .{
        .locus_dir = locus_dir,
        .update_snapshots = b.option(bool, "update-snapshots", "Rewrite the body JSON fixtures from the current output") orelse false,
        .edge_matrix_full = edge_matrix_bless or (b.option(bool, "edge-matrix", "Run every value of the edge-case matrix's ladders, not the fast tier (the nightly's), against its outcome file") orelse false),
        .edge_matrix_bless = edge_matrix_bless,
        .fingerprint = b.option(bool, "fingerprint", "Print the fingerprint's lines (src/fingerprint_test.zig), compared across platforms by the nightly") orelse false,
        .fuzz_replay = if (replay_path) |path| std.Io.Dir.cwd().readFileAlloc(b.graph.io, path, b.allocator, .limited(MAX_REPLAY_BYTES)) catch |err| std.debug.panic("-Dfuzz-replay={s}: {t}", .{ path, err }) else "",
        .renumber_seeds = b.option(u32, "renumber-seeds", "How many seeds the renumbered move (oracle_test.zig's expectRenumbered and expectRenumberedChain) stores each step's operands by: 1 by default, more for the storage-order probe") orelse 1,
        .slice_seeds = b.option(u32, "slice-seeds", "How many random solids of each kind the slice's oracle draws (boolean/section_csg_test.zig): 3 by default, 60 about a minute in ReleaseSafe") orelse 3,
        .oracle_draws = b.option(u32, "oracle-draws", "How many shapes of each length and thinness the rounding oracle draws for each owner of a distance, a height, a centroid or a hit (rounding_oracle_test.zig): 200 by default, 20000 in the nightly") orelse 200,
        .fuzz_reorder = b.option(bool, "fuzz-reorder", "Whether the 2D fuzz targets (the sketch chains, the overlay's arrangements) replay each case with its inputs reordered (test_reorder.zig; on by default, about twice a case's cost: a throughput run turns it off). The test families run it always") orelse true,
        .fuzz_draws = b.option(std.Build.LazyPath, "fuzz-draws", "The directory a fuzz worker writes each run's draws in (core's `zig build fuzz-run` reads them after a crash)"),
        .step_corpus = b.option(std.Build.LazyPath, "step-corpus", "The directory the tests write their boolean results to as STEP files, with a manifest"),
    });
    module.addOptions("test_paths", test_paths);

    const test_filters = b.option([]const []const u8, "test-filter", "Filter tests by name") orelse &.{};
    const tests = b.addTest(.{
        .root_module = module,
        .filters = test_filters,
    });
    // `zig build check` compiles a library that references every public declaration, for a
    // target the tests can't run on (wasm32-freestanding, which has no test runner).
    const check = b.addLibrary(.{
        .linkage = .static,
        .name = "locus_check",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/check.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "locus", .module = module }},
        }),
    });
    const check_step = b.step("check", "Compile every public declaration for the target (wasm32-freestanding has no test runner)");
    check_step.dependOn(&check.step);

    const test_step = b.step("test", "Run Locus's tests (through wasmtime on wasm32)");
    test_step.dependOn(&runTests(b, tests, target).step);

    // The probes' module (test/probe, docs/developing.md): what judges the kernel is tested
    // with it, natively; by themselves for the pool (core/scripts/test-locus-pool.py)
    const probe_step = b.step("test-probe", "Run the probe module's own tests and compile its probes (part of `test`)");
    test_step.dependOn(probe_step);
    if (target.result.cpu.arch != .wasm32) {
        const probe = b.createModule(.{
            .root_source_file = b.path("test/probe/probe.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "locus", .module = module }},
        });
        probe_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "locus_probe", .root_module = probe, .filters = test_filters })).step);
        for ([_][]const u8{ "example", "sketches", "sweeps", "slices", "solids" }) |name| {
            const program = b.addExecutable(.{
                .name = b.fmt("locus_probe_{s}", .{name}),
                .root_module = b.createModule(.{
                    .root_source_file = b.path(b.fmt("test/probe/{s}.zig", .{name})),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "probe", .module = probe }},
                }),
            });
            probe_step.dependOn(&program.step);
        }
    }

    // `zig build bench`: the timed cases of test/bench/main.zig against their budgets,
    // always ReleaseFast (a Debug timing says nothing about a budget)
    const bench = b.addExecutable(.{
        .name = "locus_bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/bench/main.zig"),
            .target = target,
            .optimize = .ReleaseFast,
            .imports = &.{.{ .name = "locus", .module = b.createModule(.{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = .ReleaseFast }) }},
        }),
    });
    const bench_step = b.step("bench", "Time the benchmark cases (ReleaseFast) and fail on one past its budget");
    bench_step.dependOn(&b.addRunArtifact(bench).step);

    // `zig build budgets`: the production-grade budgets (test/bench/budgets.zig), wall clock
    // and peak memory of named workloads against test/bench/budgets.txt, always ReleaseSafe
    // (as releases are built); one of them the edge matrix's full tier, its own test binary
    // here. Arguments after `--` go to the tool (`--record`, `--runs N`, `--matrix-runs N`).
    const release_safe_locus = b.createModule(.{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = .ReleaseSafe });
    const matrix_module = b.createModule(.{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = .ReleaseSafe });
    matrix_module.addOptions("test_paths", addTestPaths(b, .{ .locus_dir = locus_dir, .edge_matrix_full = true }));
    const matrix_tests = b.addTest(.{ .name = "locus_edge_matrix", .root_module = matrix_module, .filters = &.{"edge matrix"} });
    const budgets = b.addExecutable(.{
        .name = "locus_budgets",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/bench/budgets.zig"),
            .target = target,
            .optimize = .ReleaseSafe,
            .imports = &.{.{ .name = "locus", .module = release_safe_locus }},
        }),
    });
    const run_budgets = b.addRunArtifact(budgets);
    run_budgets.addArg("--matrix");
    run_budgets.addArtifactArg(matrix_tests);
    run_budgets.addPassthruArgs();
    // Timed, so never taken from the cache
    run_budgets.has_side_effects = true;
    const budgets_step = b.step("budgets", "Measure the named workloads (ReleaseSafe) and fail on one past its wall-clock or peak-memory budget");
    budgets_step.dependOn(&run_budgets.step);
}

/// What the tests read from the build (the `test_paths` options), each as its option says.
const TestPaths = struct {
    /// Where the package's sources are, for the tests that read files beside them (the
    /// snapshot fixtures): a path relative to the working directory was another file
    /// wherever the tests ran. Imported by tests alone, so no built library holds the path.
    locus_dir: []const u8,
    /// The fixtures (src/fixtures/*.json, the primitives' bodies as JSON) are rewritten from
    /// the current output instead of compared with it; the diff is reviewed like code.
    update_snapshots: bool = false,
    /// The full tier compares every case's outcome with src/fixtures/edge_matrix.txt and
    /// fails on any difference; the bless rewrites the file instead (and runs the full
    /// tier), committed on its own with the cases it changed and why (docs/architecture.md
    /// §9.2).
    edge_matrix_full: bool = false,
    edge_matrix_bless: bool = false,
    /// The fingerprint's lines printed (src/fingerprint_test.zig): a hash of each of a fixed
    /// sample of chains' results, which the nightly compares across platforms with the full
    /// matrix's outcome summary.
    fingerprint: bool = false,
    /// The fuzz finds a plain run replays (src/fuzz_test.zig): the `replay:` lines a failing
    /// chain or arrangement prints, read here so the tests touch no file system (they run
    /// under wasmtime too). Empty, the replay test skips.
    fuzz_replay: []const u8 = "",
    fuzz_reorder: bool = true,
    /// How many seeds the renumbered move stores each step's or chain's operands by
    /// (src/boolean/oracle_test.zig's `expectRenumbered`, `expectRenumberedChain`): one by
    /// default; the storage-order probe (the M5 entry gate's order class) runs twenty and
    /// more, a decision resting on the order the operands store their entities in showing
    /// under some seed where one seed may miss it.
    renumber_seeds: u32 = 1,
    /// How many random solids of each kind are drawn, sliced and judged by their own distance
    /// (src/boolean/section_csg_test.zig).
    slice_seeds: u32 = 3,
    /// How many shapes of each length and thinness each of the rounding oracle's owners is
    /// judged on (src/rounding_oracle_test.zig).
    oracle_draws: u32 = 200,
    /// Where a fuzz worker writes each run's draws as it draws them (src/fuzz_test.zig's
    /// `DrawLog`): a panic ends the worker before the run's `replay:` line is printed, and
    /// `zig build fuzz-run` (core) prints the file instead. Core passes its cache's `f/`;
    /// null, nothing is written. Fuzzing alone writes it, never a plain or wasm test run.
    fuzz_draws: ?std.Build.LazyPath = null,
    /// Where the tests write the boolean results they check as STEP, for OpenCascade to read
    /// back (src/boolean/step_corpus.zig; `pnpm check:locus-step`); null, none are.
    step_corpus: ?std.Build.LazyPath = null,
};

fn addTestPaths(b: *std.Build, paths: TestPaths) *std.Build.Step.Options {
    const options = b.addOptions();
    options.addOption([]const u8, "locus_dir", paths.locus_dir);
    options.addOption(bool, "update_snapshots", paths.update_snapshots);
    options.addOption(bool, "edge_matrix_full", paths.edge_matrix_full);
    options.addOption(bool, "edge_matrix_bless", paths.edge_matrix_bless);
    options.addOption(bool, "fingerprint", paths.fingerprint);
    options.addOption([]const u8, "fuzz_replay", paths.fuzz_replay);
    options.addOption(bool, "fuzz_reorder", paths.fuzz_reorder);
    options.addOption(u32, "renumber_seeds", paths.renumber_seeds);
    options.addOption(u32, "slice_seeds", paths.slice_seeds);
    options.addOption(u32, "oracle_draws", paths.oracle_draws);
    if (paths.fuzz_draws) |dir| options.addOptionPathUntracked("fuzz_draws", dir) else options.addOption([]const u8, "fuzz_draws", "");
    if (paths.step_corpus) |dir| options.addOptionPathUntracked("step_corpus", dir) else options.addOption([]const u8, "step_corpus", "");
    return options;
}

/// The tests run: natively as they are, on wasm32 through wasmtime (KupCAD's wasm job runs
/// them so too).
pub fn runTests(b: *std.Build, tests: *std.Build.Step.Compile, target: std.Build.ResolvedTarget) *std.Build.Step.Run {
    if (target.result.cpu.arch != .wasm32) return b.addRunArtifact(tests);
    const run = b.addSystemCommand(&.{ "wasmtime", "--" });
    run.addFileArg2(tests.getEmittedBin(), .{});
    return run;
}
