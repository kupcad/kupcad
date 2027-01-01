const std = @import("std");
const testing = std.testing;
const session_mod = @import("session.zig");
const ScriptSession = session_mod.ScriptSession;
const kernel = @import("../kernel/kernel.zig");
const BrepSolid = @import("../kernel/engines/brep/driver.zig").BrepSolid;
const MemoryVfs = @import("../vfs/memory.zig").MemoryVfs;
const api = @import("../api.zig");
const VM = @import("../vm/vm.zig").VM;

test "ScriptSession: init and deinit manage memory cleanly" {
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();

    try testing.expectEqual(@as(u64, 1), session.global_revision);
    try testing.expectEqual(@as(usize, 0), session.nodes.items.len);
}

test "ScriptSession: cancel stops the run and the kernel operation it is in, and the next evaluation starts clear" {
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();

    session.cancel();
    try testing.expect(session.vm.attention.ending());
    try testing.expect(session.vm.interrupt.requested());

    _ = try session.workspace.addModule("main.kup", "result = (cube(2) - cube(1)).volume\n");
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateWorkspace();
    try testing.expect(!session.vm.interrupt.requested());
    try testing.expectEqual(@as(f64, 7), session.vm.globals.get("result").?.asNumber());
}

test "ScriptSession: buildReverseGraph inverts workspace module dependency edges" {
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();

    // Use exact pathing to ensure dependency linker resolves correctly
    const child_path = "math.kup";
    const parent_path = "main.kup";

    const child_id = try session.workspace.addModule(child_path, "def square(x) x * x end");
    const parent_id = try session.workspace.addModule(parent_path, "import \"./math.kup\" as math; val = math.square(5)");

    try session.workspace.linkDependencies();
    try session.buildReverseGraph();

    try testing.expectEqual(@as(usize, 2), session.nodes.items.len);

    const parents = session.reverse_deps.get(child_id);
    try testing.expect(parents != null);
    try testing.expectEqual(@as(usize, 1), parents.?.items.len);
    try testing.expectEqual(parent_id, parents.?.items[0]);
}

test "ScriptSession: markFileEdited triggers reverse BFS invalidation" {
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();

    const child_path = "math.kup";
    const parent_path = "main.kup";

    const child_id = try session.workspace.addModule(child_path, "def square(x) x * x end");
    const parent_id = try session.workspace.addModule(parent_path, "import \"./math.kup\" as math; val = math.square(5)");

    try session.workspace.linkDependencies();
    try session.buildReverseGraph();

    // Mark as clean initial evaluation state
    session.nodes.items[@backingInt(child_id)].is_stale = false;
    session.nodes.items[@backingInt(parent_id)].is_stale = false;

    // Edit child file
    try session.markFileEdited(child_path);

    try testing.expectEqual(@as(u64, 2), session.global_revision);
    try testing.expect(session.nodes.items[@backingInt(child_id)].is_stale);
    try testing.expect(session.nodes.items[@backingInt(parent_id)].is_stale);
}

test "ScriptSession: evaluateModule compiles code, stores CAD handle, and applies Wyhash early cutoff" {
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();

    const file_path = "model.kup";
    const mod_id = try session.workspace.addModule(file_path, "c = cube(10.0)");

    try session.workspace.linkDependencies();
    try session.buildReverseGraph();

    // 1. Initial Evaluation
    try session.evaluateModule(mod_id);

    const node1 = &session.nodes.items[@backingInt(mod_id)];
    try testing.expect(!node1.is_stale);
    try testing.expectEqual(@as(u64, 1), node1.verified_at);
    try testing.expect(node1.cached_handle != null);
    try testing.expect(node1.output_hash != 0);

    const initial_hash = node1.output_hash;

    // Verify 10x10x10 cube volume (1000.0) from cached handle
    const vol = kernel.volume(node1.cached_handle.?);
    try testing.expectApproxEqAbs(@as(f64, 1000.0), vol, 1e-4);

    // 2. Modify code to yield the identical output geometry (variable renaming)
    try session.workspace.updateModuleSource(mod_id, "box = cube(10.0)");

    try session.markFileEdited(file_path);

    try testing.expectEqual(@as(u64, 2), session.global_revision);

    // 3. Re-evaluate module
    try session.evaluateModule(mod_id);

    const node2 = &session.nodes.items[@backingInt(mod_id)];
    try testing.expect(!node2.is_stale);
    try testing.expectEqual(@as(u64, 2), node2.verified_at);

    // Wyhash early cutoff should detect identical output_hash
    try testing.expectEqual(initial_hash, node2.output_hash);
    try testing.expect(node2.cached_handle != null);
}

test "ScriptSession: stores its own copy of the module output" {
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit(); // the cache-owned handle used to be freed twice here

    const file_path = "model.kup";
    const mod_id = try session.workspace.addModule(file_path, "c = cube(10.0)");
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateModule(mod_id);

    const node = &session.nodes.items[@backingInt(mod_id)];
    const first = node.cached_handle orelse return error.NoHandle;

    // The session copy must survive the DAG cache dropping its entry (what GC
    // eviction does once no ObjGeometry references the node).
    session.vm.clearDagCache();
    try testing.expectApproxEqAbs(@as(f64, 1000.0), kernel.volume(first), 1e-6);

    // Changing the output destroys the old copy (not the cache's handle).
    var mod = &session.workspace.modules.items[@backingInt(mod_id)];
    testing.allocator.free(mod.source);
    mod.source = try testing.allocator.dupe(u8, "c = cube(20.0)");
    try session.markFileEdited(file_path);
    try session.evaluateModule(mod_id);

    const second = session.nodes.items[@backingInt(mod_id)].cached_handle orelse return error.NoHandle;
    try testing.expectApproxEqAbs(@as(f64, 8000.0), kernel.volume(second), 1e-6);
}

test "ScriptSession: each evaluation gets the whole time limit, however long the session waited" {
    // `--watch --timeout` sets it once and builds on every edit: the time it waits for
    // one isn't a build's
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    // A second: the loop takes milliseconds, but a Debug build under the nightly
    // -Dgc-stress, or a busy machine, took past a budget of 50
    session.vm.setTimeLimit(1000);
    try testing.io.sleep(.fromMilliseconds(1100), .awake);
    // Past the instructions between two looks at the clock
    _ = try session.workspace.addModule("main.kup", "i = 0\nwhile i < 2000\n  i += 1\nend\n");
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateWorkspace();
}

test "ScriptSession: evaluateWorkspace processes multi-file dependencies and propagates early cutoffs" {
    var mem_vfs = MemoryVfs.init(testing.allocator);
    defer mem_vfs.deinit();

    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();

    session.vm.vfs = mem_vfs.vfs();

    const leaf_path = "leaf.kup";
    const root_path = "root.kup";

    const leaf_source = "c = cube(10.0); export c;";
    const root_source = "import { c as l_c } from \"./leaf.kup\"; out = l_c.translate(20.0, 0.0, 0.0); export out;";

    try mem_vfs.vfs().writeFile(leaf_path, leaf_source);
    try mem_vfs.vfs().writeFile(root_path, root_source);

    const leaf_id = try session.workspace.addModule(leaf_path, leaf_source);
    const root_id = try session.workspace.addModule(root_path, root_source);

    try session.workspace.linkDependencies();
    try session.buildReverseGraph();

    // 1. Initial full workspace evaluation
    try session.evaluateWorkspace();

    var leaf_node = &session.nodes.items[@backingInt(leaf_id)];
    var root_node = &session.nodes.items[@backingInt(root_id)];

    try testing.expectEqual(@as(u64, 1), leaf_node.verified_at);
    try testing.expectEqual(@as(u64, 1), root_node.verified_at);
    try testing.expectEqual(@as(u64, 1), leaf_node.changed_at);
    try testing.expectEqual(@as(u64, 1), root_node.changed_at);

    // 2. Modify the leaf script to yield the EXACT SAME topological geometry
    const new_leaf_source = "c = cube(x: 10.0, y: 10.0, z: 10.0); export c;";
    try mem_vfs.vfs().writeFile(leaf_path, new_leaf_source);

    try session.workspace.updateModuleSource(leaf_id, new_leaf_source);

    // Invalidates leaf.kup and reverse-BFS invalidates root.kup
    try session.markFileEdited(leaf_path);
    try testing.expectEqual(@as(u64, 2), session.global_revision);

    // 3. Re-evaluate workspace
    try session.evaluateWorkspace();

    leaf_node = &session.nodes.items[@backingInt(leaf_id)];
    root_node = &session.nodes.items[@backingInt(root_id)];

    // Both files were verified topologically in revision 2
    try testing.expectEqual(@as(u64, 2), leaf_node.verified_at);
    try testing.expectEqual(@as(u64, 2), root_node.verified_at);

    // THE CRITICAL EARLY CUTOFF ASSERTION:
    // Leaf node was re-evaluated so its verified timestamp updated,
    // but because its Wyhash matched, the early cutoff intercepted the downstream propagation!
    // Root node's `changed_at` MUST remain 1, proving the parent kernel operation was bypassed!
    try testing.expectEqual(@as(u64, 1), root_node.changed_at);
}

test "ScriptSession: deep dependency chain short-circuits propagation on identical intermediate output" {
    var mem_vfs = MemoryVfs.init(testing.allocator);
    defer mem_vfs.deinit();

    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    session.vm.vfs = mem_vfs.vfs();

    const a_source = "out = cube(10.0); export out;";
    const b_source = "import { out as a_out } from \"./a.kup\"; out_b = a_out.translate(5.0, 0.0, 0.0); export out_b;";
    const c_source = "import { out_b as b_out } from \"./b.kup\"; out_c = b_out.translate(0.0, 5.0, 0.0); export out_c;";

    try mem_vfs.vfs().writeFile("a.kup", a_source);
    try mem_vfs.vfs().writeFile("b.kup", b_source);
    try mem_vfs.vfs().writeFile("c.kup", c_source);

    // A -> B -> C
    const a_id = try session.workspace.addModule("a.kup", a_source);
    const b_id = try session.workspace.addModule("b.kup", b_source);
    const c_id = try session.workspace.addModule("c.kup", c_source);

    try session.workspace.linkDependencies();
    try session.buildReverseGraph();

    try session.evaluateWorkspace();

    // Change 'A' source code but maintain identical geometric output
    const new_a_source = "x = cube(10.0); out = x; export out;";
    try mem_vfs.vfs().writeFile("a.kup", new_a_source);

    try session.workspace.updateModuleSource(a_id, new_a_source);

    try session.markFileEdited("a.kup");
    try session.evaluateWorkspace();

    const a_node = &session.nodes.items[@backingInt(a_id)];
    const b_node = &session.nodes.items[@backingInt(b_id)];
    const c_node = &session.nodes.items[@backingInt(c_id)];

    // ALL verified_at timestamps updated to 2 during the topological pass
    try testing.expectEqual(@as(u64, 2), a_node.verified_at);
    try testing.expectEqual(@as(u64, 2), b_node.verified_at);
    try testing.expectEqual(@as(u64, 2), c_node.verified_at);

    // Downstream B and C changed_at timestamps remain 1 because A's output matched, completely bypassing B and C!
    try testing.expectEqual(@as(u64, 1), b_node.changed_at);
    try testing.expectEqual(@as(u64, 1), c_node.changed_at);
}

test "ScriptSession: gracefully halts evaluation on syntax error and leaves downstream stale" {
    var mem_vfs = MemoryVfs.init(testing.allocator);
    defer mem_vfs.deinit();

    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    session.vm.vfs = mem_vfs.vfs();

    const a_source = "out = cube(10.0); export out;";
    const b_source = "import { out as a_out } from \"./a.kup\"; out_b = a_out.translate(5.0, 0.0, 0.0); export out_b;";

    try mem_vfs.vfs().writeFile("a.kup", a_source);
    try mem_vfs.vfs().writeFile("b.kup", b_source);

    const a_id = try session.workspace.addModule("a.kup", a_source);
    const b_id = try session.workspace.addModule("b.kup", b_source);

    try session.workspace.linkDependencies();
    try session.buildReverseGraph();

    // Initial evaluation succeeds
    try session.evaluateWorkspace();

    // Introduce a syntax error in A
    const bad_a_source = "out = cube(10.0; export out;";
    try mem_vfs.vfs().writeFile("a.kup", bad_a_source);

    try session.workspace.updateModuleSource(a_id, bad_a_source);

    try session.markFileEdited("a.kup");

    const err = session.evaluateWorkspace();
    try testing.expectError(error.ParseError, err);

    const a_node = &session.nodes.items[@backingInt(a_id)];
    const b_node = &session.nodes.items[@backingInt(b_id)];

    try testing.expect(a_node.is_stale);
    try testing.expect(b_node.is_stale);
}

test "ScriptSession: keeps the failing parse, with resolver errors, until the next evaluation" {
    var mem_vfs = MemoryVfs.init(testing.allocator);
    defer mem_vfs.deinit();

    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    session.vm.vfs = mem_vfs.vfs();

    // Valid syntax, but the resolver rejects it; the workspace's own parse skips the
    // resolver, so the build used to report "0 syntax errors" and no message.
    const bad = "f = ->(x) { break x }\ncube(1)";
    try mem_vfs.vfs().writeFile("a.kup", bad);
    const a_id = try session.workspace.addModule("a.kup", bad);
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();

    try testing.expectError(error.ParseError, session.evaluateWorkspace());
    const failure = session.failure orelse return error.MissingFailure;
    try testing.expectEqual(a_id, failure.module);
    try testing.expectEqual(@as(usize, 1), failure.diagnostics.len);
    try testing.expectEqualStrings("Cannot use 'break' outside of a loop", failure.diagnostics[0].message);

    const good = "cube(1)";
    try mem_vfs.vfs().writeFile("a.kup", good);
    try session.workspace.updateModuleSource(a_id, good);
    try session.markFileEdited("a.kup");
    try session.evaluateWorkspace();
    try testing.expect(session.failure == null);
}

test "ScriptSession: a compile error is kept as the failure, with its location" {
    var mem_vfs = MemoryVfs.init(testing.allocator);
    defer mem_vfs.deinit();

    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    session.vm.vfs = mem_vfs.vfs();

    const bad = "w = 1\ncube = 5";
    try mem_vfs.vfs().writeFile("a.kup", bad);
    const a_id = try session.workspace.addModule("a.kup", bad);
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();

    try testing.expectError(error.CompileError, session.evaluateWorkspace());
    const failure = session.failure orelse return error.MissingFailure;
    try testing.expectEqual(a_id, failure.module);
    try testing.expectEqual(@as(usize, 1), failure.diagnostics.len);
    try testing.expectEqualStrings("'cube' is a built-in and can't be assigned", failure.diagnostics[0].message);
    try testing.expectEqual(@as(u32, 6), failure.diagnostics[0].loc.offset); // start of line 2
}

test "ScriptSession: params reach param() on every evaluation" {
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();

    // Registering the standard library makes a new `params` map; values injected once,
    // before the first evaluation, used to be wiped by it.
    var params: api.ParamValues = .{};
    defer params.deinit(testing.allocator);
    try params.put(testing.allocator, "w", .{ .number = 20 });
    session.setParams(&params);

    const mod_id = try session.workspace.addModule("model.kup", "w = param(:w, default: 1)\ncube(w)");
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateModule(mod_id);
    const node = &session.nodes.items[@backingInt(mod_id)];
    try testing.expectApproxEqAbs(@as(f64, 8000.0), kernel.volume(node.cached_handle.?), 1e-4);

    // An edit re-evaluates with the same parameters, and setParams replaces them.
    var none: api.ParamValues = .{};
    session.setParams(&none);
    try session.workspace.updateModuleSource(mod_id, "w = param(:w, default: 5)\ncube(w)");
    try session.markFileEdited("model.kup");
    try session.evaluateModule(mod_id);
    try testing.expectApproxEqAbs(@as(f64, 125.0), kernel.volume(node.cached_handle.?), 1e-4);
}

test "ScriptSession: new parameters run every module again, though no source changed" {
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    const a_id = try session.workspace.addModule("a.kup", "cube(param(:w, default: 2))\n");
    const b_id = try session.workspace.addModule("b.kup", "cube(param(:w, default: 2) + 1)\n");
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateWorkspace();

    var params: api.ParamValues = .{};
    defer params.deinit(testing.allocator);
    try params.put(testing.allocator, "w", .{ .number = 3 });
    session.setParams(&params);
    try session.evaluateWorkspace();
    try testing.expectApproxEqAbs(@as(f64, 27), kernel.volume(session.nodes.items[@backingInt(a_id)].cached_handle.?), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 64), kernel.volume(session.nodes.items[@backingInt(b_id)].cached_handle.?), 1e-9);
}

test "ScriptSession: a data file a module read runs it, and its importers, again when it changes" {
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    var files = MemoryVfs.init(testing.allocator);
    defer files.deinit();
    session.vm.vfs = files.vfs();
    try files.vfs().writeFile("size.json", "{\"side\": 2}");
    // The VM imports a module from its file system, as the session evaluates it from its own
    const lib_source = "side = import_json(\"size.json\")[:side]\nexport side\n";
    try files.vfs().writeFile("lib.kup", lib_source);

    const lib_id = try session.workspace.addModule("lib.kup", lib_source);
    const main_id = try session.workspace.addModule("main.kup", "import { side } from \"./lib.kup\"\ncube(side)\n");
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateWorkspace();
    const main_node = &session.nodes.items[@backingInt(main_id)];
    try testing.expectApproxEqAbs(@as(f64, 8), kernel.volume(main_node.cached_handle.?), 1e-9);
    const lib_node = &session.nodes.items[@backingInt(lib_id)];
    try testing.expectEqual(@as(usize, 1), lib_node.files_read.items.len);
    try testing.expectEqualStrings("size.json", lib_node.files_read.items[0]);

    // No module read this one; the sources are the same, so only the data reruns them
    try testing.expect(!try session.markDataFileEdited("other.json"));
    try files.vfs().writeFile("size.json", "{\"side\": 3}");
    try testing.expect(try session.markDataFileEdited("size.json"));
    try testing.expect(main_node.is_stale);
    try session.evaluateWorkspace();
    try testing.expectApproxEqAbs(@as(f64, 27), kernel.volume(main_node.cached_handle.?), 1e-9);
    try testing.expect(!lib_node.must_run);
}

test "ScriptSession: removeModule drops its output and the modules after it keep theirs" {
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    _ = try session.workspace.addModule("closed.kup", "cube(1)");
    _ = try session.workspace.addModule("open.kup", "cube(2)");
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateWorkspace();

    try session.removeModule("closed.kup");
    try session.removeModule("closed.kup"); // already gone

    try testing.expectEqual(@as(usize, 1), session.nodes.items.len);
    try testing.expectEqual(@as(usize, 1), session.workspace.modules.items.len);
    const kept = session.nodes.items[0].cached_handle.?;
    try testing.expectApproxEqAbs(@as(f64, 8.0), kernel.volume(kept), 1e-9);
    try session.evaluateWorkspace();
}

test "ScriptSession: removing the module that failed clears the failure" {
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    _ = try session.workspace.addModule("ok.kup", "cube(1)");
    _ = try session.workspace.addModule("broken.kup", "cube(");
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try testing.expectError(error.ParseError, session.evaluateWorkspace());
    try testing.expect(session.failure != null);

    try session.removeModule("broken.kup");
    try testing.expect(session.failure == null);
    try session.evaluateWorkspace();
}

/// Evaluates `source` as the module `name`, then `changed` as its next version; returns
/// the two output hashes.
fn hashesOf(session: *ScriptSession, name: []const u8, source: []const u8, changed: []const u8) ![2]u64 {
    const mod_id = try session.workspace.addModule(name, source);
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateModule(mod_id);
    const first = session.nodes.items[@backingInt(mod_id)].output_hash;
    try session.workspace.updateModuleSource(mod_id, changed);
    try session.markFileEdited(name);
    try session.evaluateModule(mod_id);
    return .{ first, session.nodes.items[@backingInt(mod_id)].output_hash };
}

test "ScriptSession: the output fingerprint sees a colour change and a hole moved inside the part" {
    // It was the bounding box and volume alone, so neither reached the viewport.
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    const coloured = try hashesOf(&session, "colour.kup", "c = cube(10)", "c = cube(10).material(color: \"#FF0000\")");
    try testing.expect(coloured[0] != coloured[1]);
    const moved = try hashesOf(&session, "hole.kup", "c = cube(10) - cube(2).translate(2, 2, 2)", "c = cube(10) - cube(2).translate(5, 5, 5)");
    try testing.expect(moved[0] != moved[1]);
    const same = try hashesOf(&session, "same.kup", "c = cube(10)", "box = cube(10)");
    try testing.expectEqual(same[0], same[1]);
}

test "ScriptSession: an exact part's fingerprint sees what its mesh would show, and makes no mesh" {
    // The result was meshed in full after every run only to be hashed, and an export meshed it again
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    const exact = "CAD.config(engine: :brep)\n";
    const pairs = [_]struct { []const u8, []const u8, bool }{
        .{ "c = cylinder(r: 5, h: 10)", "rod = cylinder(r: 5, h: 10)", true },
        .{ "c = cube(10)", "c = cube(10).material(color: \"#FF0000\")", false },
        .{ "c = cube(10) - cube(2).translate(2, 2, 2)", "c = cube(10) - cube(2).translate(5, 5, 5)", false },
        .{ "c = cylinder(r: 5, h: 10)", "CAD.config(resolution: { segments: 16 })\nc = cylinder(r: 5, h: 10)", false },
    };
    inline for (pairs, 0..) |pair, i| {
        const hashes = try hashesOf(&session, std.fmt.comptimePrint("exact{d}.kup", .{i}), exact ++ pair[0], exact ++ pair[1]);
        try testing.expectEqual(pair[2], hashes[0] == hashes[1]);
        const kept = session.nodes.items[session.nodes.items.len - 1].cached_handle.?;
        const solid: *const BrepSolid = @ptrCast(@alignCast(kept.ptr));
        try testing.expect(solid.mesh == null and solid.preview == null);
    }
}

test "ScriptSession: materials and ghosts don't accumulate across runs" {
    // The session's VM kept every material and ghost of every run, so each viewport
    // export carried all of them.
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    const src = "ghost { cube(1) }\nc = cube(10).material(color: \"#FF0000\")";
    const mod_id = try session.workspace.addModule("m.kup", src);
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateModule(mod_id);
    // The ghost's material and the red one; one ghost.
    try testing.expectEqual(@as(usize, 2), session.vm.dag_builder.materials.items.len);
    try testing.expectEqual(@as(usize, 1), session.vm.display_list.items.len);
    try session.workspace.updateModuleSource(mod_id, src ++ "\n");
    try session.markFileEdited("m.kup");
    try session.evaluateModule(mod_id);
    try testing.expectEqual(@as(usize, 2), session.vm.dag_builder.materials.items.len);
    try testing.expectEqual(@as(usize, 1), session.vm.display_list.items.len);
}

test "ScriptSession: a module run again keeps the colours of the Solids it imports" {
    // Each run cleared the materials while the VM's import cache kept the imported Solids,
    // which name theirs by id: after an edit of main.kup the red box was blue (the run's
    // first material) and the green one named a material past the table, which a glTF can't
    // hold (validators refuse it, three.js's loader throws).
    var files = MemoryVfs.init(testing.allocator);
    defer files.deinit();
    var session = try ScriptSession.init(testing.allocator, testing.io, files.vfs());
    defer session.deinit();
    const part = "red_box = cube(10).material(color: \"#FF0000\")\ngreen_box = cube(5).translate(20, 0, 0).material(color: \"#00FF00\")\nexport { red_box, green_box }\n";
    const main = "import { red_box, green_box } from \"./part.kup\"\nblue = cube(3).translate(-10, 0, 0).material(color: \"#0000FF\")\n[red_box, green_box, blue]\n";
    try files.vfs().writeFile("part.kup", part);
    _ = try session.workspace.addModule("part.kup", part);
    const main_id = try session.workspace.addModule("main.kup", main);
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateWithImports("main.kup");
    try session.workspace.updateModuleSource(main_id, main ++ "# edited\n");
    try session.markFileEdited("main.kup");
    try session.evaluateWithImports("main.kup");

    const parts = @import("../exporters/parts.zig");
    const colours = [_][3]u8{ .{ 0xFF, 0, 0 }, .{ 0, 0xFF, 0 }, .{ 0, 0, 0xFF } };
    for (session.vm.finalValue().asArray().items.items, colours) |solid, rgb| {
        try testing.expectEqual(rgb, (parts.materialOf(&session.vm, solid) orelse return error.NoMaterial).rgb);
    }
    // Every primitive of the glTF names one of its materials
    const gltf = try api.exportModelFromVm(testing.allocator, &session.vm, .gltf, .{});
    defer testing.allocator.free(gltf);
    const json = try std.json.parseFromSlice(std.json.Value, testing.allocator, gltf, .{});
    defer json.deinit();
    const materials = json.value.object.get("materials").?.array.items.len;
    for (json.value.object.get("meshes").?.array.items) |mesh| for (mesh.object.get("primitives").?.array.items) |primitive| {
        try testing.expect(@as(usize, @intCast(primitive.object.get("material").?.integer)) < materials);
    };
}

test "ScriptSession: a long editing session keeps the geometry graph to what it uses" {
    // Every edit added its nodes to the graph for good: 200 edits of one part left 609.
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    // Compaction as the graph doubles, from the start rather than past 1 MiB
    session.vm.dag_builder.compaction_floor = 0;
    session.vm.dag_builder.compact_at = 0;
    var buf: [256]u8 = undefined;
    for (0..200) |i| {
        const src = try std.mem.print(&buf, "a = cube({d}) + sphere(2).translate(x: {d})\nb = a - cylinder(r: 1, h: 30)\nb", .{ 1 + i % 7, i });
        _ = try session.workspace.upsertModule("part.kup", src);
        try session.workspace.linkDependencies();
        try session.buildReverseGraph();
        try session.markFileEdited("part.kup");
        try session.evaluateWorkspace();
    }
    try testing.expect(session.vm.dag_builder.nodes.items.len < 64);
}

/// A session over in-memory `files`, each added as a module, linked and evaluated once.
const Chain = struct {
    files: MemoryVfs,
    session: ScriptSession,

    fn init(self: *Chain, modules: []const [2][]const u8) !void {
        return self.initWith(modules, &.{});
    }

    /// init, with `data` files (a font, JSON) the modules read, which aren't modules.
    fn initWith(self: *Chain, modules: []const [2][]const u8, data: []const [2][]const u8) !void {
        self.files = MemoryVfs.init(testing.allocator);
        errdefer self.files.deinit();
        self.session = try ScriptSession.init(testing.allocator, testing.io, .none);
        errdefer self.session.deinit();
        self.session.vm.vfs = self.files.vfs();
        for (data) |d| try self.files.vfs().writeFile(d[0], d[1]);
        for (modules) |m| {
            try self.files.vfs().writeFile(m[0], m[1]);
            _ = try self.session.workspace.addModule(m[0], m[1]);
        }
        try self.session.workspace.linkDependencies();
        try self.session.buildReverseGraph();
        try self.session.evaluateWorkspace();
    }

    fn deinit(self: *Chain) void {
        self.session.deinit();
        self.files.deinit();
    }

    fn edit(self: *Chain, path: []const u8, source: []const u8) !void {
        try self.files.vfs().writeFile(path, source);
        try self.session.workspace.updateModuleSource(self.session.workspace.path_to_id.get(path).?, source);
        try self.session.markFileEdited(path);
        try self.session.evaluateWorkspace();
    }

    fn node(self: *Chain, path: []const u8) *@import("session.zig").SessionNode {
        return &self.session.nodes.items[@backingInt(self.session.workspace.path_to_id.get(path).?)];
    }
};

test "ScriptSession: a module that exports what it computed from an import passes a change of the import on" {
    // A module without a shape was fingerprinted by its source alone: b.kup's never
    // changes, so c.kup kept the cube a.kup's old side made.
    const cases = [_][]const u8{
        "import { side } from \"./a.kup\"\ndouble = side * 2\nexport double\n",
        "export { side as double } from \"./a.kup\"\n",
        // A function: not hashed by content, so it counts as changed whenever b runs again
        "import { side } from \"./a.kup\"\ndef double = side\nexport double\n",
    };
    const uses = [_][]const u8{ "cube(double)\n", "cube(double)\n", "cube(double())\n" };
    const sizes = [_][2]f64{ .{ 4, 6 }, .{ 2, 3 }, .{ 2, 3 } };
    for (cases, uses, sizes) |b, use, size| {
        errdefer std.debug.print("b.kup:\n{s}\n", .{b});
        const c = try std.mem.concat(testing.allocator, u8, &.{ "import { double } from \"./b.kup\"\n", use });
        defer testing.allocator.free(c);
        var chain: Chain = undefined;
        try chain.init(&.{ .{ "a.kup", "side = 2\nexport side\n" }, .{ "b.kup", b }, .{ "c.kup", c } });
        defer chain.deinit();
        try testing.expectApproxEqAbs(size[0] * size[0] * size[0], kernel.volume(chain.node("c.kup").cached_handle.?), 1e-9);
        try chain.edit("a.kup", "side = 3\nexport side\n");
        try testing.expectApproxEqAbs(size[1] * size[1] * size[1], kernel.volume(chain.node("c.kup").cached_handle.?), 1e-9);
    }
}

test "ScriptSession: a module that runs again and exports the same values stops the re-evaluation" {
    var chain: Chain = undefined;
    try chain.init(&.{
        .{ "a.kup", "side = 2\nexport side\n" },
        .{ "b.kup", "import { side } from \"./a.kup\"\ndouble = side * 2\nexport double\n" },
        .{ "c.kup", "import { double } from \"./b.kup\"\ncube(double)\n" },
    });
    defer chain.deinit();
    try chain.edit("a.kup", "side = 1 + 1 # the same value\nexport side\n");
    // a.kup ran again; its export didn't change, so b.kup and c.kup didn't run
    try testing.expectEqual(@as(u64, 1), chain.node("a.kup").changed_at);
    try testing.expectEqual(@as(u64, 1), chain.node("b.kup").changed_at);
    try testing.expectEqual(@as(u64, 1), chain.node("c.kup").changed_at);
}

test "ScriptSession: a module that exports the same Font again stops the re-evaluation" {
    // A Font wasn't hashed by content, so a module exporting one counted as changed every
    // time it ran, and every module importing it ran again
    var chain: Chain = undefined;
    try chain.initWith(&.{
        .{ "a.kup", "import brand from \"./Test.otf\"\nexport brand\n" },
        .{ "b.kup", "import { brand } from \"./a.kup\"\ntext(\"AV\", font: brand).extrude(1)\n" },
    }, &.{.{ "Test.otf", @embedFile("../core/test_fonts/gpos-kerning.otf") }});
    defer chain.deinit();
    try chain.edit("a.kup", "import brand from \"./Test.otf\" # the same font\nexport brand\n");
    try testing.expectEqual(@as(u64, 1), chain.node("a.kup").changed_at);
    try testing.expectEqual(@as(u64, 1), chain.node("b.kup").changed_at);
}

test "ScriptSession: a module whose data broke runs again, not taken for its last output" {
    var files = MemoryVfs.init(testing.allocator);
    defer files.deinit();
    var session = try ScriptSession.init(testing.allocator, testing.io, files.vfs());
    defer session.deinit();
    session.vm.mute_errors = true; // the failed runs' errors would print to the test log
    try files.vfs().writeFile("size.json", "{\"side\": 2}");
    _ = try session.workspace.addModule("a.kup", "cube(import_json(\"size.json\")[:side])\n");
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateWorkspace();

    // The second evaluation took it for up to date, its last cube still its output
    try files.vfs().writeFile("size.json", "{");
    try testing.expect(try session.markDataFileEdited("size.json"));
    try testing.expectError(error.RuntimeError, session.evaluateWorkspace());
    try testing.expectError(error.RuntimeError, session.evaluateWorkspace());
}

test "ScriptSession: evaluateWithImports runs a module and what it imports, and another that fails doesn't stop it" {
    var files = MemoryVfs.init(testing.allocator);
    defer files.deinit();
    var session = try ScriptSession.init(testing.allocator, testing.io, files.vfs());
    defer session.deinit();

    const lib_source = "side = 3\nexport side\n";
    try files.vfs().writeFile("lib.kup", lib_source);
    const broken_id = try session.workspace.addModule("broken.kup", "cube(\n");
    const lib_id = try session.workspace.addModule("lib.kup", lib_source);
    const main_id = try session.workspace.addModule("main.kup", "import { side } from \"./lib.kup\"\ncube(side)\n");
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();

    try session.evaluateWithImports("main.kup");
    try testing.expect(!session.nodes.items[@backingInt(lib_id)].is_stale);
    try testing.expectApproxEqAbs(@as(f64, 27), kernel.volume(session.nodes.items[@backingInt(main_id)].cached_handle.?), 1e-9);
    try testing.expect(session.nodes.items[@backingInt(broken_id)].is_stale);

    // The whole workspace still stops at it
    try testing.expectError(error.ParseError, session.evaluateWorkspace());
    try testing.expectError(error.UnknownModule, session.evaluateWithImports("missing.kup"));
}

/// What an observer was told of each run: the module, whether it ran without an error, and
/// the number it left last, read from the VM as the run left it.
const Seen = struct {
    runs: std.ArrayList(Run) = .empty,

    const Run = struct { path: []const u8, ok: bool, last: ?f64 };

    fn observer(self: *Seen) session_mod.RunObserver {
        return .{ .context = self, .ran = ran };
    }

    fn ran(context: *anyopaque, run: session_mod.ModuleRun) void {
        const self: *Seen = @ptrCast(@alignCast(context));
        const last = run.vm.finalValue();
        self.runs.append(testing.allocator, .{
            .path = run.path,
            .ok = run.ok,
            .last = if (last.isNumber()) last.asNumber() else null,
        }) catch @panic("out of memory");
    }
};

test "ScriptSession: an observer is told of each run, with what the run left, failed runs too" {
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    session.vm.mute_errors = true; // the failed run's error would print to the test log
    var seen: Seen = .{};
    defer seen.runs.deinit(testing.allocator);
    session.observer = seen.observer();

    const id = try session.workspace.addModule("a.kup", "x = 2\nx * 3\n");
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateWorkspace();
    try testing.expectEqual(@as(usize, 1), seen.runs.items.len);
    try testing.expectEqualStrings("a.kup", seen.runs.items[0].path);
    try testing.expect(seen.runs.items[0].ok);
    try testing.expectEqual(@as(?f64, 6), seen.runs.items[0].last);

    // Up to date, it doesn't run; a module that doesn't parse doesn't run either
    try session.evaluateWorkspace();
    try session.workspace.updateModuleSource(id, "x = (\n");
    try session.markFileEdited("a.kup");
    try testing.expectError(error.ParseError, session.evaluateWorkspace());
    try testing.expectEqual(@as(usize, 1), seen.runs.items.len);

    try session.workspace.updateModuleSource(id, "raise \"boom\"\n");
    try session.markFileEdited("a.kup");
    try testing.expectError(error.RuntimeError, session.evaluateWorkspace());
    try testing.expectEqual(@as(usize, 2), seen.runs.items.len);
    try testing.expect(!seen.runs.items[1].ok);
}

test "ScriptSession: a module that failed runs again once its source is back to the one it last ran without an error" {
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    session.vm.mute_errors = true; // the failed runs' errors would print to the test log
    var seen: Seen = .{};
    defer seen.runs.deinit(testing.allocator);
    session.observer = seen.observer();

    const good = "x = 2\nx * 3\n";
    const id = try session.workspace.addModule("a.kup", good);
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateWorkspace();

    // Its source broken, then put back: the source was its last good run's, so it was taken
    // for up to date, and the failure for what it last did (an editor's preview kept it)
    const Broken = struct { source: []const u8, err: anyerror };
    for ([_]Broken{
        .{ .source = "x = (\n", .err = error.ParseError },
        .{ .source = "cube = 5\n", .err = error.CompileError },
        .{ .source = "raise \"boom\"\n", .err = error.RuntimeError },
    }) |broken| {
        try session.workspace.updateModuleSource(id, broken.source);
        try session.markFileEdited("a.kup");
        try testing.expectError(broken.err, session.evaluateWorkspace());
        try session.workspace.updateModuleSource(id, good);
        try session.markFileEdited("a.kup");
        const runs = seen.runs.items.len;
        try session.evaluateWorkspace();
        try testing.expectEqual(runs + 1, seen.runs.items.len);
        try testing.expect(seen.runs.items[runs].ok);
        try testing.expectEqual(@as(?f64, 6), seen.runs.items[runs].last);
    }
}

test "ScriptSession: runAgain runs a module whose inputs are the same, and not its importers when its output is the same too" {
    var files = MemoryVfs.init(testing.allocator);
    defer files.deinit();
    var session = try ScriptSession.init(testing.allocator, testing.io, files.vfs());
    defer session.deinit();
    var seen: Seen = .{};
    defer seen.runs.deinit(testing.allocator);
    session.observer = seen.observer();

    const lib_source = "side = 3\nexport side\n";
    try files.vfs().writeFile("lib.kup", lib_source);
    _ = try session.workspace.addModule("lib.kup", lib_source);
    _ = try session.workspace.addModule("main.kup", "import { side } from \"./lib.kup\"\ncube(side)\n");
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateWorkspace();
    try testing.expectEqual(@as(usize, 2), seen.runs.items.len);

    // Its output is the same, so main.kup doesn't run again
    try session.runAgain("lib.kup");
    try session.evaluateWorkspace();
    try testing.expectEqual(@as(usize, 3), seen.runs.items.len);
    try testing.expectEqualStrings("lib.kup", seen.runs.items[2].path);
    try session.runAgain("main.kup");
    try session.evaluateWorkspace();
    try testing.expectEqualStrings("main.kup", seen.runs.items[3].path);
    try testing.expectError(error.UnknownModule, session.runAgain("missing.kup"));
}

/// lib.kup and main.kup added to `session`, over `files`, and run once: main.kup imports
/// lib.kup through the VM, which caches it.
fn runLibAndMain(session: *ScriptSession, files: *MemoryVfs, lib_source: []const u8, main_source: []const u8) !void {
    try files.vfs().writeFile("lib.kup", lib_source);
    _ = try session.workspace.addModule("lib.kup", lib_source);
    _ = try session.workspace.addModule("main.kup", main_source);
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateWorkspace();
}

/// main.kup's source replaced, and the workspace evaluated: lib.kup, unchanged, comes from
/// the VM's import cache.
fn editMain(session: *ScriptSession, source: []const u8) !void {
    try session.workspace.updateModuleSource(session.workspace.path_to_id.get("main.kup").?, source);
    try session.markFileEdited("main.kup");
    try session.evaluateWorkspace();
}

fn mainVolume(session: *ScriptSession) f64 {
    const id = session.workspace.path_to_id.get("main.kup").?;
    return kernel.volume(session.nodes.items[@backingInt(id)].cached_handle.?);
}

/// A model whose last line alone an edit changes: six balls united, and a cube of `side` on them.
/// Every ball is moved: a move by nothing is no node of its own, and the tests count results.
fn ballsAndCube(comptime side: comptime_int) []const u8 {
    return std.fmt.comptimePrint("parts = (0...6).map {{ |i| sphere(r: 4, segments: 64).translate(x: 5 + i * 5) }}\nbase = union(parts)\nbase + cube({d})\n", .{side});
}

/// A session over main.kup alone, evaluated once.
fn runMain(session: *ScriptSession, files: *MemoryVfs, source: []const u8) !void {
    try files.vfs().writeFile("main.kup", source);
    _ = try session.workspace.addModule("main.kup", source);
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateWorkspace();
}

test "ScriptSession: an edit builds only what it changed, whenever the collector runs" {
    // A run forgets its script's variables first, so what the last run evaluated belonged
    // to nothing until this one had made its shapes again: the first collection in between
    // threw it all away, and whether one fell there was the heap's chance
    var files = MemoryVfs.init(testing.allocator);
    defer files.deinit();
    var session = try ScriptSession.init(testing.allocator, testing.io, files.vfs());
    defer session.deinit();
    try runMain(&session, &files, comptime ballsAndCube(1));
    // The ball, its six copies, their union, the cube and the model
    try testing.expectEqual(@as(usize, 10), session.vm.results_built);

    // A collection at every allocation: none may cost the edit a result
    session.vm.gc.stress = true;
    try editMain(&session, comptime ballsAndCube(2));
    try testing.expectEqual(@as(usize, 12), session.vm.results_built); // the cube and the model

    // What the edit left behind is gone once the pass ends: the old cube and the old model
    try testing.expectEqual(@as(usize, 0), session.vm.carried_results.count());
    try editMain(&session, comptime ballsAndCube(1));
    try testing.expectEqual(@as(usize, 14), session.vm.results_built);
}

test "ScriptSession: a result held from the last run keeps its colour, whatever an edit colours first" {
    // A Solid's mesh holds its material's slot, and its node is known by what the material
    // is: were the table cleared between runs (as it was, with no import cached), the red
    // cube found again after the edit would show in the edit's first colour
    var files = MemoryVfs.init(testing.allocator);
    defer files.deinit();
    var session = try ScriptSession.init(testing.allocator, testing.io, files.vfs());
    defer session.deinit();
    const red_cube = "cube(10).material(color: \"#FF0000\")\n";
    try runMain(&session, &files, red_cube);
    const built = session.vm.results_built;
    try editMain(&session, "ball = sphere(1).material(color: \"#0000FF\")\n" ++ red_cube);
    try testing.expectEqual(built, session.vm.results_built); // the cube is the one it was

    const gltf = try api.exportModelFromVm(testing.allocator, &session.vm, .gltf, .{});
    defer testing.allocator.free(gltf);
    const json = try std.json.parseFromSlice(std.json.Value, testing.allocator, gltf, .{});
    defer json.deinit();
    const materials = json.value.object.get("materials").?.array.items;
    try testing.expectEqual(@as(usize, 1), materials.len);
    const colour = materials[0].object.get("pbrMetallicRoughness").?.object.get("baseColorFactor").?.array.items;
    try testing.expectEqual(@as(i64, 1), colour[0].integer); // red
    try testing.expectEqual(@as(i64, 0), colour[2].integer);
}

test "ScriptSession: what the last run left is not what an edit is refused for" {
    // Under a memory limit the model before the edit still counted, nothing of it being
    // collected until the script allocated: a model of half the limit failed at its first
    // edit with an OutOfMemoryError (`--watch` and the editor, at 1 GiB)
    var files = MemoryVfs.init(testing.allocator);
    defer files.deinit();
    var session = try ScriptSession.init(testing.allocator, testing.io, files.vfs());
    defer session.deinit();
    try runMain(&session, &files, comptime ballsAndCube(1));
    // Room for the model once, and little more
    session.vm.setMemoryLimit(session.vm.gc.countedBytes() + 256 * 1024);

    try editMain(&session, comptime ballsAndCube(2));
    try testing.expect(session.failure == null);
    try testing.expect(mainVolume(&session) > 8);
    try testing.expect(session.vm.gc.countedBytes() <= session.vm.gc.max_memory_limit.?);
}

test "ScriptSession: an import from the VM's cache declares its module's parameters again" {
    var files = MemoryVfs.init(testing.allocator);
    defer files.deinit();
    var session = try ScriptSession.init(testing.allocator, testing.io, files.vfs());
    defer session.deinit();
    try runLibAndMain(&session, &files, "side = param(:t, default: 3)\nexport side\n", "import { side } from \"./lib.kup\"\ncube(param(:t))\n");
    try testing.expectApproxEqAbs(@as(f64, 27), mainVolume(&session), 1e-9);

    // param(:t) raised a NameError: the run's registry starts empty, and the cache hit
    // declared nothing
    try editMain(&session, "import { side } from \"./lib.kup\"\ncube(param(:t) + 1)\n");
    try testing.expectApproxEqAbs(@as(f64, 64), mainVolume(&session), 1e-9);
}

test "ScriptSession: a parameter an import declares again takes the import's declaration from the VM's cache too" {
    var files = MemoryVfs.init(testing.allocator);
    defer files.deinit();
    var session = try ScriptSession.init(testing.allocator, testing.io, files.vfs());
    defer session.deinit();
    try runLibAndMain(&session, &files, "side = param(:t, default: 3)\nexport side\n", "param(:t, default: 1)\nimport { side } from \"./lib.kup\"\ncube(param(:t))\n");
    try testing.expectApproxEqAbs(@as(f64, 27), mainVolume(&session), 1e-9);

    // The cache kept the parameters the registry grew by, and :t, declared first by
    // main.kup, wasn't among them: it was main.kup's default of 1
    try editMain(&session, "param(:t, default: 1)\nimport { side } from \"./lib.kup\"\ncube(param(:t) + 1)\n");
    try testing.expectApproxEqAbs(@as(f64, 64), mainVolume(&session), 1e-9);
}

test "ScriptSession: the settings a module's run puts in force (CAD.config) are its run's alone" {
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    const a_id = try session.workspace.addModule("a.kup", "CAD.config(engine: :brep)\nside = 1\n");
    const b_id = try session.workspace.addModule("b.kup", "cube(2)\n");
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateModule(a_id);
    try session.evaluateModule(b_id);
    try testing.expectEqual(.manifold, session.nodes.items[@backingInt(b_id)].cached_handle.?.engine);
}

test "ScriptSession: the settings an import puts in force (CAD.config) end with it, whether it runs or comes from the VM's cache" {
    var files = MemoryVfs.init(testing.allocator);
    defer files.deinit();
    var session = try ScriptSession.init(testing.allocator, testing.io, files.vfs());
    defer session.deinit();
    // The cube was B-Rep when lib.kup ran, and Manifold when it came from the cache
    const main_source = "import { part } from \"./lib.kup\"\npart + cube(1)\n";
    try runLibAndMain(&session, &files, "part = cube(2)\nCAD.config(engine: :brep)\nexport part\n", main_source);
    try testing.expectApproxEqAbs(@as(f64, 8), mainVolume(&session), 1e-9);
    try editMain(&session, main_source ++ "\n");
    try testing.expectApproxEqAbs(@as(f64, 8), mainVolume(&session), 1e-9);
}

test "ScriptSession: an import runs with the default settings, not its importer's" {
    var files = MemoryVfs.init(testing.allocator);
    defer files.deinit();
    var session = try ScriptSession.init(testing.allocator, testing.io, files.vfs());
    defer session.deinit();
    try runLibAndMain(&session, &files, "part = cube(2)\nexport part\n", "CAD.config(engine: :brep)\nimport { part } from \"./lib.kup\"\npart\n");
    const main_id = session.workspace.path_to_id.get("main.kup").?;
    try testing.expectEqual(.manifold, session.nodes.items[@backingInt(main_id)].cached_handle.?.engine);
}

test "ScriptSession: a module's run's warnings are kept with it, until its next run" {
    var session = try ScriptSession.init(testing.allocator, testing.io, .none);
    defer session.deinit();
    // What the script prints kept in its run's report, as a preview's is: a session's run
    // prints `warn` to stderr otherwise (tests mute errors already, not what is printed),
    // which the test runner shows as a failed command though every test passes. Set on the
    // VM, not its print handler, which each module's run registers again.
    session.vm.previewing = true;
    const id = try session.workspace.addModule("part.kup", "CAD.config(engine: :brep)\npart = cube(1)\nwarn(\"thin wall: \", part.volume)\nnil\n");
    try session.workspace.linkDependencies();
    try session.buildReverseGraph();
    try session.evaluateWorkspace();
    const node = &session.nodes.items[@backingInt(id)];
    try testing.expectEqual(@as(usize, 1), node.warnings.items.len);
    try testing.expectEqual(@as(u32, 3), node.warnings.items[0].position.?.line);

    try session.workspace.updateModuleSource(id, "cube(1)\n");
    try session.markFileEdited("part.kup");
    try session.evaluateWorkspace();
    try testing.expectEqual(@as(usize, 0), node.warnings.items.len);
}

test "ScriptSession: a module calls a def by its bare name, its own or an import's, on every run" {
    var files = MemoryVfs.init(testing.allocator);
    defer files.deinit();
    var session = try ScriptSession.init(testing.allocator, testing.io, files.vfs());
    defer session.deinit();
    // lib.kup ran first, as a module of its own: its `def lib_part` was a variable to
    // main.kup, whose bare `lib_part` read the function, and so was main.kup's own `part`
    // in its next run
    const main_source = "import { lib_part } from \"./lib.kup\"\ndef part\n  lib_part + cube(1)\nend\npart\n";
    try runLibAndMain(&session, &files, "def lib_part\n  cube(2)\nend\nexport lib_part\n", main_source);
    try testing.expectApproxEqAbs(@as(f64, 8), mainVolume(&session), 1e-9);
    try editMain(&session, main_source ++ "\n");
    try testing.expectApproxEqAbs(@as(f64, 8), mainVolume(&session), 1e-9);
}

test "ScriptSession: a module edited again and again keeps one namespace, its old versions' freed" {
    var files = MemoryVfs.init(testing.allocator);
    defer files.deinit();
    var session = try ScriptSession.init(testing.allocator, testing.io, files.vfs());
    defer session.deinit();
    const main_source = "import { part, grow } from \"./lib.kup\"\ngrow(part)\n";
    try runLibAndMain(&session, &files, "part = cube(1)\ndef grow(s)\n  s.scale(2)\nend\nexport part\nexport grow\n", main_source);
    const lib_id = session.workspace.path_to_id.get("lib.kup").?;
    // A collection at every allocation: nothing a run or an import still uses is freed
    session.vm.gc.stress = true;
    defer session.vm.gc.stress = false;
    for (2..6) |side| {
        const source = try std.fmt.allocPrint(testing.allocator, "part = cube({d})\ndef grow(s)\n  s.scale(2)\nend\nexport part\nexport grow\n", .{side});
        defer testing.allocator.free(source);
        try files.vfs().writeFile("lib.kup", source);
        try session.workspace.updateModuleSource(lib_id, source);
        try session.markFileEdited("lib.kup");
        try session.evaluateWorkspace();
        session.vm.gc.collectGarbage(&session.vm, false);
        // Each import of it made one, and every version's stayed
        try testing.expectEqual(@as(usize, 1), session.vm.module_namespaces.items.len);
        const grown: f64 = @floatFromInt(2 * side);
        try testing.expectApproxEqAbs(grown * grown * grown, mainVolume(&session), 1e-9);
    }
}

/// A terminal's debugger that only counts its pauses, and steps on from each.
const Stepping = struct {
    session: ScriptSession,
    pauses: usize = 0,

    fn open(vm: *VM) void {
        const session: *ScriptSession = @alignCast(@fieldParentPtr("vm", vm));
        const self: *Stepping = @alignCast(@fieldParentPtr("session", session));
        self.pauses += 1;
        if (vm.debugging) |debugging| debugging.goOn(vm, .step_in, .line);
    }
};

test "ScriptSession: a run that calls debugger, in a module it imports too, is compiled to step through; any other isn't" {
    const cases = [_]struct { script: []const u8, lib: []const u8, pauses: usize }{
        .{ .script = "a = 1\nb = 2", .lib = "", .pauses = 0 },
        .{ .script = "a = 1\ndebugger\nb = 2", .lib = "", .pauses = 2 },
        // At the call, back in the script, and at its last line
        .{ .script = "import { f } from \"./lib.kup\"\nf()\nb = 2", .lib = "def f\n  debugger\nend\nexport { f }", .pauses = 2 },
        .{ .script = "import { f } from \"./lib.kup\"\nb = f", .lib = "f = 1\nexport { f }", .pauses = 0 },
    };
    for (cases) |case| {
        var files: MemoryVfs = .init(testing.allocator);
        defer files.deinit();
        try files.vfs().writeFile("lib.kup", case.lib);
        var stepping: Stepping = .{ .session = try .init(testing.allocator, testing.io, files.vfs()) };
        const session = &stepping.session;
        defer session.deinit();
        session.vm.debugger_handler = Stepping.open;
        _ = try session.workspace.addModule("main.kup", case.script);
        try session.buildReverseGraph();
        try session.evaluateWorkspace();
        try testing.expectEqual(case.pauses, stepping.pauses);
        try testing.expectEqual(case.pauses > 0, session.debugging != null);
    }
}
