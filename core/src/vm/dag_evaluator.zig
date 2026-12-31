//! Evaluates the geometry DAG the VM builds into kernel shapes: a post-order walk on an
//! explicit stack that reuses results from `vm.dag_cache` and `vm.cs_cache`, batches chains
//! of unions into one kernel call, and keeps the shapes it makes within the vertex budget. Entry points
//! `evaluateDAG` and `evaluateCrossSectionDAG`, called from vm.zig.

const std = @import("std");
const limits = @import("../core/limits.zig");
const path_mod = @import("../core/path.zig");
const dag = @import("dag.zig");
const error_kind = @import("error_kind.zig");
const kernel = @import("../kernel/kernel.zig");
const geom = @import("../core/geometry_handle.zig");
const VM = @import("vm.zig").VM;
const EngineConfig = @import("../core/engine_config.zig").EngineConfig;
const loft_mod = @import("../core/loft.zig");

/// What the evaluator tells the VM's Progress while it runs, the geometry kernel's time.
pub const EVALUATING_STEP = "evaluating geometry";
/// A shape whose sizes or points the kernel can't compute with (kernel.MAX_COORDINATE).
const OUT_OF_RANGE_FMT = "{s}: a coordinate reaches past {e} mm from the origin, the most the geometry kernel computes with";

/// Tagged handle to safely track unconsumed 2D/3D resources during evaluation
pub const ValueHandle = union(enum) {
    geometry: geom.GeometryHandle,
    cross_section: geom.CrossSectionHandle,
    array: []geom.GeometryHandle,

    pub fn destruct(self: ValueHandle, allocator: std.mem.Allocator) void {
        switch (self) {
            .geometry => |h| kernel.destruct(h),
            .cross_section => |h| kernel.destructCrossSection(h),
            .array => |arr| {
                for (arr) |h| kernel.destruct(h);
                allocator.free(arr);
            },
        }
    }
};

/// A value on the intermediate stack plus who owns it.
/// `owned == false` means vm.dag_cache (or vm.cs_cache, for a sketch) owns the handle (a
/// cache hit, or a result already inserted into the cache) and the evaluator must never
/// destroy it.
pub const StackEntry = struct {
    value: ValueHandle,
    owned: bool,
};

/// Dynamic intermediate value stack replacing recursive C++ object returns
pub const IntermediateStack = struct {
    handles: std.ArrayList(StackEntry) = .empty,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) IntermediateStack {
        return .{ .allocator = allocator };
    }

    /// Pushes a freshly created handle; destroys it if the push itself fails.
    pub fn pushOwned(self: *IntermediateStack, handle: ValueHandle) !void {
        self.handles.append(self.allocator, .{ .value = handle, .owned = true }) catch |err| {
            handle.destruct(self.allocator);
            return err;
        };
    }

    /// Pushes a handle owned by someone else (the DAG cache).
    pub fn pushBorrowed(self: *IntermediateStack, handle: ValueHandle) !void {
        try self.handles.append(self.allocator, .{ .value = handle, .owned = false });
    }

    pub fn pop(self: *IntermediateStack) StackEntry {
        std.debug.assert(self.handles.items.len > 0);
        // Universally compatible across Zig versions
        const val = self.handles.items[self.handles.items.len - 1];
        self.handles.items.len -= 1;
        return val;
    }

    /// Releases a consumed operand: destroys it only if the evaluator owns it.
    pub fn release(self: *IntermediateStack, entry: StackEntry) void {
        if (entry.owned) entry.value.destruct(self.allocator);
    }

    /// Error-path cleanup: destroys only evaluator-owned handles. Cache-owned
    /// entries are left to vm.dag_cache, otherwise they would be freed twice.
    pub fn destructOwned(self: *IntermediateStack) void {
        while (self.handles.items.len > 0) {
            self.release(self.pop());
        }
        self.handles.deinit(self.allocator);
    }
};

fn geometryOf(entry: StackEntry) !geom.GeometryHandle {
    return switch (entry.value) {
        .geometry => |h| h,
        else => error.RuntimeError,
    };
}

fn crossSectionOf(entry: StackEntry) !geom.CrossSectionHandle {
    return switch (entry.value) {
        .cross_section => |h| h,
        else => error.RuntimeError,
    };
}

/// A kernel operation returned no result (`VM.kernelFailed`, by the operation's script name).
fn kernelFailed(vm: *VM, tag: dag.DAGTag) error{ RuntimeError, Canceled } {
    return vm.kernelFailed(dag.scriptName(tag));
}

/// Raises a GeometryError naming the kernel's range unless each of `coordinates` (the sizes
/// or the points a `tag` leaf gives the kernel) is within it, on either engine: past it
/// their products overflow, and Manifold crashed building such a polygon.
fn requireInRange(vm: *VM, tag: dag.DAGTag, coordinates: []const f64) error{RuntimeError}!void {
    if (!kernel.inRange(coordinates)) return vm.fail(.GeometryError, OUT_OF_RANGE_FMT, .{ dag.scriptName(tag), kernel.MAX_COORDINATE });
}

/// The coordinates of `points` (pairs or triples), one after another.
fn coordinatesOf(points: anytype) []const f64 {
    return std.mem.bytesAsSlice(f64, std.mem.sliceAsBytes(points));
}

/// Raises the vertex-limit error when `verts` passes the limit: the `max_vertices` of
/// `config`, or what the run's memory limit holds when that is fewer (a kernel's peak is
/// about limits.PEAK_BYTES_PER_VERTEX, and its memory is counted only once a node is
/// finished: under a 512 MB limit an operation within max_vertices took 3 GB). `estimated`
/// is set for a check made before the kernel runs, from what the operation's inputs imply.
/// `name`: the method the script called (dag.nameOf).
fn checkVertexLimit(vm: *VM, name: []const u8, verts: usize, config: EngineConfig, comptime estimated: bool) error{RamBudgetExceeded}!void {
    const verb = if (estimated) "would produce about" else "produced";
    const by_memory = if (vm.gc.max_memory_limit) |bytes| @max(bytes / limits.PEAK_BYTES_PER_VERTEX, 1) else std.math.maxInt(usize);
    if (verts <= @min(config.max_vertices, by_memory)) return;
    if (by_memory < config.max_vertices) {
        _ = vm.raiseError(.GeometryError, "{s} " ++ verb ++ " {d} vertices, above the {d} the memory limit of {d} bytes has room for; lower the resolution (segments:) or simplify the model", .{ name, verts, by_memory, vm.gc.max_memory_limit.? });
    } else {
        _ = vm.raiseError(.GeometryError, "{s} " ++ verb ++ " {d} vertices, above the {d}-vertex limit; lower the resolution (segments:) or simplify the model", .{ name, verts, config.max_vertices });
    }
    return error.RamBudgetExceeded;
}

/// An operation whose result multiplies its inputs (a Minkowski sum, an extrusion's
/// slices, a revolution's segments) is checked against the vertex limit before the kernel
/// allocates it. The limit used to apply only to the finished mesh, by which time the
/// kernel could already have run out of memory, which aborts the process (it is built
/// without exceptions, so a failed allocation can't be caught).
fn checkEstimatedVertices(vm: *VM, name: []const u8, factors: []const usize, config: EngineConfig) error{RamBudgetExceeded}!void {
    var verts: usize = 1;
    for (factors) |f| verts = std.math.mul(usize, verts, f) catch std.math.maxInt(usize);
    return checkVertexLimit(vm, name, verts, config, true);
}

/// A hull of a curved solid needs an engine that hulls curved faces, not just vertices.
fn requireFlatOrCurvedHull(vm: *VM, solid: geom.GeometryHandle) !void {
    if (kernel.hasCurvedFaces(solid)) try vm.requireFeature(solid.engine, .curved_solid_hull);
}

const EvalState = enum {
    visit,
    execute,
};

/// Whether `tag` moves a solid without changing its mesh: the vertex count is its
/// operand's, and a valid solid stays valid (the numbers are finite, checked where the
/// script gives them), so the result checks the evaluator makes on every fresh solid
/// have nothing to find. They also cost more than the transform: Manifold applies a
/// transform lazily, composing a chain of them into one matrix, and asking for the status
/// or the vertex count applies it then and there, so a chain of 200 translates took 12×
/// the time of one.
fn isPureTransform(tag: dag.DAGTag) bool {
    return switch (tag) {
        .translate, .rotate, .scale, .mirror, .transform_matrix => true,
        else => false,
    };
}

/// The operands of the chain of booleans of one kind under `root`, left to right in `chain`,
/// so the kernel does them in one batch: one call sorts and merges N shapes, where the chain
/// made N − 1 calls, each over a growing result (300 parts took 60× the batch). A union,
/// `((a + b) + c) + d` as a script's `acc = acc + part` loop builds it, flattens on both
/// sides; a difference, `((a - b) - c) - d` from `acc = acc - hole`, only down its left side,
/// since `a - b - c` is `a` less `b` and `c` (a difference on its right is no part of the
/// chain): `a` first, then what it loses. Sketches' chains as solids'. A node of the chain
/// already in the cache is one operand, so after an edit only the new parts join the cached
/// rest. A union takes each operand once: the geometry graph makes a shape built twice one
/// node, and `a + a` is `a`, while the kernel matched every corner of each copy against every
/// other's (2,000 copies of one rectangle, an SVG's `use`s, took 3 s and 450 MB; 20,000, a
/// SVG import, ran past 27 GB). A node of the chain reached again is walked once.
fn collectChainOperands(vm: *VM, chain: *std.ArrayList(dag.DAGNodeIndex), root: dag.DAGNode) !void {
    chain.clearRetainingCapacity();
    const b = &vm.dag_builder;
    // In the chain: a node of the root's kind that isn't cached already
    const ofChain = struct {
        fn check(v: *VM, tag: dag.DAGTag, idx: dag.DAGNodeIndex) ?dag.DAGNode {
            if (idx >= v.dag_builder.nodes.items.len) return null;
            const node = v.dag_builder.nodes.items[idx];
            if (node.tag != tag) return null;
            const hash = v.dag_builder.node_hashes.items[idx];
            if (v.holds(hash)) return null;
            return node;
        }
    }.check;
    switch (root.tag) {
        .union_op, .cs_union_op => {
            var work: std.ArrayList(dag.DAGNodeIndex) = .empty;
            defer work.deinit(vm.allocator);
            var seen: std.AutoHashMapUnmanaged(dag.DAGNodeIndex, void) = .empty;
            defer seen.deinit(vm.allocator);
            const p = b.getBinaryPayload(root);
            try work.appendSlice(vm.allocator, &.{ p.right, p.left });
            while (work.pop()) |idx| {
                if ((try seen.getOrPut(vm.allocator, idx)).found_existing) continue;
                if (ofChain(vm, root.tag, idx)) |node| {
                    const q = b.getBinaryPayload(node);
                    try work.appendSlice(vm.allocator, &.{ q.right, q.left });
                    continue;
                }
                try chain.append(vm.allocator, idx);
            }
        },
        .difference_op, .cs_difference_op => {
            // Down the left side, the right operands met last first: put back in order after
            var p = b.getBinaryPayload(root);
            try chain.append(vm.allocator, p.right);
            while (ofChain(vm, root.tag, p.left)) |node| {
                p = b.getBinaryPayload(node);
                try chain.append(vm.allocator, p.right);
            }
            try chain.append(vm.allocator, p.left);
            std.mem.reverse(dag.DAGNodeIndex, chain.items);
        },
        else => unreachable,
    }
}

/// The boolean of a chain (collectChainOperands) over the top `count` operands of `v_stack`,
/// in one kernel call: a union of them all, or the first less the rest.
fn executeChain(vm: *VM, v_stack: *IntermediateStack, config: EngineConfig, tag: dag.DAGTag, count: usize) !void {
    const entries = try vm.allocator.alloc(StackEntry, count);
    defer vm.allocator.free(entries);
    var i: usize = count;
    while (i > 0) {
        i -= 1;
        entries[i] = v_stack.pop();
    }
    defer for (entries) |e| v_stack.release(e);
    const op: kernel.BooleanOp = switch (tag) {
        .union_op, .cs_union_op => .union_op,
        .difference_op, .cs_difference_op => .difference_op,
        else => unreachable,
    };
    switch (tag) {
        .union_op, .difference_op => {
            const handles = try vm.allocator.alloc(geom.GeometryHandle, count);
            defer vm.allocator.free(handles);
            for (entries, handles) |e, *h| {
                h.* = try geometryOf(e);
                try vm.requireSameEngine(handles[0].engine, h.engine);
            }
            try vm.requireBoolean(handles);
            const result = kernel.batchBoolean(vm.allocator, handles, op) orelse return kernelFailed(vm, tag);
            try v_stack.pushOwned(.{ .geometry = maybeSimplify(config, result) });
        },
        .cs_union_op, .cs_difference_op => {
            const sketches = try vm.allocator.alloc(geom.CrossSectionHandle, count);
            defer vm.allocator.free(sketches);
            for (entries, sketches) |e, *cs| {
                cs.* = try crossSectionOf(e);
                try vm.requireSameEngine(sketches[0].engine, cs.engine);
            }
            try vm.requireFeature(sketches[0].engine, .sketch_boolean);
            // The kernel holds them all at once, and several times over: a circle of 2048
            // segments repeated 10,000 times took gigabytes before there was a result to count
            var verts: usize = 0;
            for (sketches) |cs| verts +|= kernel.crossSectionNumVerts(cs);
            try checkVertexLimit(vm, dag.scriptName(tag), verts, config, true);
            try pushSketch(vm, v_stack, tag, kernel.crossSectionBatchBoolean(vm.allocator, sketches, op));
        },
        else => unreachable,
    }
}

/// Unions or hulls the top `count` operands of `v_stack` in one kernel call, as a batch
/// node asks.
fn executeBatch(vm: *VM, v_stack: *IntermediateStack, config: EngineConfig, tag: dag.DAGTag, count: usize) !void {
    if (count == 0) return error.RuntimeError;
    const is_union = tag == .batch_union_op;

    const entries = try vm.allocator.alloc(StackEntry, count);
    defer vm.allocator.free(entries);
    // Pop in reverse order to restore original left-to-right hierarchy
    var i: usize = count;
    while (i > 0) {
        i -= 1;
        entries[i] = v_stack.pop();
    }
    defer for (entries) |e| v_stack.release(e);

    const handles = try vm.allocator.alloc(geom.GeometryHandle, count);
    defer vm.allocator.free(handles);
    for (entries, handles) |e, *h| {
        h.* = try geometryOf(e);
        try vm.requireSameEngine(handles[0].engine, h.engine);
    }
    if (is_union) try vm.requireBoolean(handles);
    if (!is_union) for (handles) |h| try requireFlatOrCurvedHull(vm, h);

    const result = if (is_union)
        kernel.batchBoolean(vm.allocator, handles, .union_op) orelse return kernelFailed(vm, tag)
    else
        kernel.batchHull(vm.allocator, handles) orelse return kernelFailed(vm, tag);

    try v_stack.pushOwned(.{ .geometry = maybeSimplify(config, result) });
}

pub const EvaluationFrame = struct {
    node_idx: dag.DAGNodeIndex,
    state: EvalState = .visit,
    /// For a boolean at the top of a chain of its kind: how many operands the chain was
    /// flattened to (see collectChainOperands), when not the node's own two; 0 for every
    /// other node.
    operands: u32 = 0,
};

pub const EvaluationFrameStack = struct {
    frames: std.ArrayList(EvaluationFrame) = .empty,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) EvaluationFrameStack {
        return .{ .allocator = allocator };
    }

    pub fn push(self: *EvaluationFrameStack, node_idx: dag.DAGNodeIndex) !void {
        try self.frames.append(self.allocator, .{ .node_idx = node_idx });
    }

    pub fn pop(self: *EvaluationFrameStack) EvaluationFrame {
        std.debug.assert(self.frames.items.len > 0);
        const val = self.frames.items[self.frames.items.len - 1];
        self.frames.items.len -= 1;
        return val;
    }

    pub fn deinit(self: *EvaluationFrameStack) void {
        self.frames.deinit(self.allocator);
    }
};

fn evaluateInternal(vm: *VM, root_node_idx: dag.DAGNodeIndex) anyerror!ValueHandle {
    vm.progress.step(EVALUATING_STEP, null);
    defer vm.progress.done(EVALUATING_STEP);
    const in_kernel = vm.enterKernel();
    defer in_kernel.leave();
    var v_stack = IntermediateStack.init(vm.allocator);
    // Only evaluator-owned entries are destroyed on error; see StackEntry.
    errdefer v_stack.destructOwned();

    var f_stack = EvaluationFrameStack.init(vm.allocator);
    defer f_stack.deinit();

    // The operands of the boolean chain being visited (collectChainOperands).
    var chain: std.ArrayList(dag.DAGNodeIndex) = .empty;
    defer chain.deinit(vm.allocator);

    try f_stack.push(root_node_idx);

    while (f_stack.frames.items.len > 0) {
        if (vm.cancel_token.load(.acquire)) return error.Canceled;
        if (vm.pastDeadline()) return vm.failTimeLimit();

        const frame = &f_stack.frames.items[f_stack.frames.items.len - 1];
        if (frame.node_idx >= vm.dag_builder.nodes.items.len) {
            return vm.fail(.RuntimeError, "internal error: geometry node {d} is out of range", .{frame.node_idx});
        }

        // The hash covers the node's settings, so it is the whole key: the same shape made
        // under another engine, tolerance or resolution is another node.
        const node_hash = vm.dag_builder.node_hashes.items[frame.node_idx];
        if (try pushCached(vm, &v_stack, node_hash)) {
            _ = f_stack.pop();
            continue;
        }

        const node = vm.dag_builder.nodes.items[frame.node_idx];
        if (frame.state == .visit) {
            // Post-order: the operands are evaluated first, and the node when it is met again.
            frame.state = .execute;
            try pushOperands(vm, &f_stack, &chain, frame, node);
        } else {
            const operands = frame.operands;
            _ = f_stack.pop();
            // The settings the node was made under, whatever is in force now.
            const config = vm.dag_builder.settings(node.settings);
            switch (operands) {
                // A union of one shape is that shape, on the stack already
                1 => {},
                0 => try executeNode(vm, &v_stack, node, config),
                else => try executeChain(vm, &v_stack, config, node.tag, operands),
            }
            try cacheResult(vm, &v_stack, node, node_hash, config);
        }
    }

    std.debug.assert(v_stack.handles.items.len == 1);
    const result = v_stack.pop();
    v_stack.handles.deinit(vm.allocator); // Free the dynamic array on success
    // Borrowed from vm.dag_cache (a solid) or vm.cs_cache (a sketch).
    return result.value;
}

/// Pushes the cached result of the node with `node_hash`, borrowed, if there is one.
fn pushCached(vm: *VM, v_stack: *IntermediateStack, node_hash: u64) !bool {
    if (vm.dag_cache.get(node_hash)) |cached| {
        try v_stack.pushBorrowed(.{ .geometry = cached });
    } else if (vm.cs_cache.get(node_hash)) |cached| {
        try v_stack.pushBorrowed(.{ .cross_section = cached });
    } else return false;
    vm.useResult(node_hash);
    return true;
}

/// Pushes the frames of `node`'s operands, in reverse so they are evaluated left to right.
fn pushOperands(vm: *VM, f_stack: *EvaluationFrameStack, chain: *std.ArrayList(dag.DAGNodeIndex), frame: *EvaluationFrame, node: dag.DAGNode) !void {
    const b = &vm.dag_builder;
    switch (node.tag) {
        .union_op, .difference_op, .cs_union_op, .cs_difference_op => {
            try collectChainOperands(vm, chain, node);
            // Two operands: the plain binary boolean. More: a batch of them; one, a union of a
            // shape with itself. The count goes on the frame before anything is pushed
            // (pushing may move the frames).
            if (chain.items.len != 2) frame.operands = @intCast(chain.items.len);
            try pushAll(f_stack, chain.items);
        },
        .intersection_op, .minkowski, .cs_intersection_op => {
            const p = b.getBinaryPayload(node);
            try pushAll(f_stack, &.{ p.left, p.right });
        },
        // Each stores its operand ('target') first in its extra_data payload
        .translate, .rotate, .scale, .mirror, .hull, .erode, .trim_by_plane, .set_material, .set_name, .cs_set_material, .cs_set_name, .transform_matrix, .project_op, .slice_op, .offset, .cs_transform, .extrude, .revolve => {
            try f_stack.push(b.extra_data.items[node.data]);
        },
        .loft => {
            const p = b.getLoftPayload(node);
            try pushAll(f_stack, &.{ p.base, p.top });
        },
        .batch_union_op, .batch_hull_op, .cs_hull_op => try pushAll(f_stack, b.getBatchUnionPayload(node)),
        .empty_solid, .empty_sketch, .cube, .cylinder, .sphere, .polyhedron_op, .concrete, .square, .rounded_square, .closed_path, .circle, .polygon, .polygons_even_odd => {},
    }
}

/// Pushes a frame for each of `nodes`, the last first, so the first is evaluated first.
fn pushAll(f_stack: *EvaluationFrameStack, nodes: []const dag.DAGNodeIndex) !void {
    var i: usize = nodes.len;
    while (i > 0) {
        i -= 1;
        try f_stack.push(nodes[i]);
    }
}

/// Builds `node` from its operands, which are on top of `v_stack` (popped and released
/// here, so they are freed, if owned, on both success and error paths), and pushes the
/// result. Kernel calls never consume their inputs and always return new handles.
fn executeNode(vm: *VM, v_stack: *IntermediateStack, node: dag.DAGNode, config: EngineConfig) !void {
    switch (node.tag) {
        .empty_solid, .cube, .cylinder, .sphere, .polyhedron_op, .concrete, .empty_sketch, .square, .rounded_square, .closed_path, .circle, .polygon, .polygons_even_odd => try buildLeaf(vm, v_stack, node, config),
        .union_op, .difference_op, .intersection_op, .minkowski, .erode, .translate, .rotate, .scale, .mirror, .transform_matrix, .trim_by_plane, .hull => try executeSolidOp(vm, v_stack, node, config),
        .set_material, .set_name, .cs_set_material, .cs_set_name => try executeLabel(vm, v_stack, node),
        .batch_union_op, .batch_hull_op => try executeBatch(vm, v_stack, config, node.tag, vm.dag_builder.getBatchUnionPayload(node).len),
        .extrude, .revolve, .loft => try executeSweep(vm, v_stack, node, config),
        .slice_op, .project_op, .offset, .cs_transform, .cs_union_op, .cs_difference_op, .cs_intersection_op => try executeSketchOp(vm, v_stack, node),
        .cs_hull_op => try executeSketchHull(vm, v_stack, node.tag, vm.dag_builder.getBatchUnionPayload(node).len),
    }
}

/// Pushes a kernel's new solid, or raises its failure.
fn pushSolid(vm: *VM, v_stack: *IntermediateStack, tag: dag.DAGTag, handle: ?geom.GeometryHandle) !void {
    try v_stack.pushOwned(.{ .geometry = handle orelse return kernelFailed(vm, tag) });
}

/// Pushes a kernel's new sketch, or raises its failure.
fn pushSketch(vm: *VM, v_stack: *IntermediateStack, tag: dag.DAGTag, handle: ?geom.CrossSectionHandle) !void {
    try v_stack.pushOwned(.{ .cross_section = handle orelse return kernelFailed(vm, tag) });
}

/// A shape made from its parameters alone: a primitive solid or sketch, or a concrete leaf.
fn buildLeaf(vm: *VM, v_stack: *IntermediateStack, node: dag.DAGNode, config: EngineConfig) !void {
    const b = &vm.dag_builder;
    switch (node.tag) {
        .empty_solid => {
            try vm.requireFeature(config.engine, .empty);
            try pushSolid(vm, v_stack, node.tag, kernel.empty(&config));
        },
        .cube => {
            const p = b.getCubeDimensions(node);
            try requireInRange(vm, node.tag, &.{ p.x, p.y, p.z });
            try pushSolid(vm, v_stack, node.tag, kernel.cube(&config, p.x, p.y, p.z, p.center));
        },
        .cylinder => {
            const p = b.getCylinderPayload(node);
            try requireInRange(vm, node.tag, &.{ p.r1, p.r2, p.height });
            if (p.r1 != p.r2) try vm.requireFeature(config.engine, .cone);
            try checkVertexLimit(vm, dag.nameOf(node), kernel.cylinderVertices(&config, p.r1, p.r2, p.segments), config, true);
            try pushSolid(vm, v_stack, node.tag, kernel.cylinder(&config, p.r1, p.r2, p.height, p.center, p.segments));
        },
        .sphere => {
            try vm.requireFeature(config.engine, .sphere);
            const p = b.getSpherePayload(node);
            try requireInRange(vm, node.tag, &.{p.radius});
            try checkVertexLimit(vm, dag.nameOf(node), kernel.sphereVertices(&config, p.segments), config, true);
            try pushSolid(vm, v_stack, node.tag, kernel.sphere(&config, p.radius, p.segments));
        },
        .polyhedron_op => {
            const p = b.getPolyhedronPayload(node);
            try requireInRange(vm, node.tag, coordinatesOf(p.pts));
            try pushSolid(vm, v_stack, node.tag, kernel.polyhedron(&config, vm.allocator, p.pts, p.faces));
        },
        .concrete => {
            // Owned by dag_builder.concrete_leaves: borrow it, never cache it. A released
            // leaf is reachable from no live shape, so nothing evaluates it.
            if (node.data >= b.concrete_leaves.items.len) return error.RuntimeError;
            try v_stack.pushBorrowed(.{ .geometry = b.concrete_leaves.items[node.data].handle orelse return error.RuntimeError });
        },
        .empty_sketch => {
            try vm.requireFeature(config.engine, .empty);
            try pushSketch(vm, v_stack, node.tag, kernel.emptySketch(&config));
        },
        .square => {
            const p = b.getSquarePayload(node);
            try requireInRange(vm, node.tag, &.{ p.x, p.y });
            try pushSketch(vm, v_stack, node.tag, kernel.square(&config, p.x, p.y, p.center));
        },
        .circle => {
            const p = b.getCirclePayload(node);
            try requireInRange(vm, node.tag, &.{p.radius});
            try checkVertexLimit(vm, dag.nameOf(node), kernel.circleVertices(&config, p.segments), config, true);
            try pushSketch(vm, v_stack, node.tag, kernel.circle(&config, p.radius, p.segments));
        },
        .rounded_square => {
            // The kernel gets the rectangle itself: the exact engine keeps its arcs, the
            // mesh engine chords them as the leaf did before
            const rect = b.getRoundedSquarePayload(node);
            try requireInRange(vm, node.tag, &rect.extremes());
            try pushSketch(vm, v_stack, node.tag, kernel.roundedSquare(&config, vm.allocator, rect));
        },
        .closed_path => {
            const closed = try b.readClosedPath(vm.allocator, node);
            defer closed.deinit(vm.allocator);
            // Every coordinate the path reaches: its points, an arc's circle's extent, a
            // curve's controls (the curve stays within their hull)
            var reach: std.ArrayList(f64) = .empty;
            defer reach.deinit(vm.allocator);
            try reach.appendSlice(vm.allocator, &closed.start);
            for (closed.segments) |segment| {
                try reach.appendSlice(vm.allocator, &segment.to);
                if (segment.arc) |arc| try reach.appendSlice(vm.allocator, &.{ arc.center[0] - arc.radius, arc.center[1] - arc.radius, arc.center[0] + arc.radius, arc.center[1] + arc.radius });
                if (segment.cubic) |cubic| try reach.appendSlice(vm.allocator, &.{ cubic.c1[0], cubic.c1[1], cubic.c2[0], cubic.c2[1] });
            }
            try requireInRange(vm, node.tag, reach.items);
            try pushSketch(vm, v_stack, node.tag, kernel.closedPath(&config, vm.allocator, closed.start, closed.segments, closed.chords));
        },
        .polygon => {
            const pts = try readPoints(vm, b.extra_data.items[node.data], b.extra_data.items[node.data + 1]);
            defer vm.allocator.free(pts);
            try requireInRange(vm, node.tag, coordinatesOf(pts));
            try pushSketch(vm, v_stack, node.tag, kernel.polygon(&config, vm.allocator, pts));
        },
        .polygons_even_odd => {
            const contours = try vm.allocator.alloc([][2]f64, b.extra_data.items[node.data]);
            // Empty slots make the deferred free safe after a partial allocation failure.
            @memset(contours, &.{});
            defer {
                for (contours) |c| vm.allocator.free(c);
                vm.allocator.free(contours);
            }
            for (contours, 0..) |*contour, i| {
                const at = node.data + 1 + i * 2;
                contour.* = try readPoints(vm, b.extra_data.items[at], b.extra_data.items[at + 1]);
                try requireInRange(vm, node.tag, coordinatesOf(contour.*));
            }
            try pushSketch(vm, v_stack, node.tag, kernel.polygonsEvenOdd(&config, vm.allocator, contours));
        },
        else => unreachable,
    }
}

/// `count` points of a polygon (x, y each) from the builder's numbers at `start`.
fn readPoints(vm: *VM, start: u32, count: u32) ![][2]f64 {
    const numbers = vm.dag_builder.numbers.items;
    const pts = try vm.allocator.alloc([2]f64, count);
    for (pts, 0..) |*pt, i| pt.* = .{ numbers[start + i * 2], numbers[start + i * 2 + 1] };
    return pts;
}

/// A solid made from solids: a boolean or Minkowski sum of two, or one moved or changed.
fn executeSolidOp(vm: *VM, v_stack: *IntermediateStack, node: dag.DAGNode, config: EngineConfig) !void {
    const b = &vm.dag_builder;
    switch (node.tag) {
        .union_op, .difference_op, .intersection_op, .minkowski => {
            const right = v_stack.pop();
            defer v_stack.release(right);
            const left = v_stack.pop();
            defer v_stack.release(left);
            const left_handle = try geometryOf(left);
            const right_handle = try geometryOf(right);
            try vm.requireSameEngine(left_handle.engine, right_handle.engine);
            if (node.tag == .minkowski) try vm.requireFeature(left_handle.engine, .minkowski) else try vm.requireBoolean(&.{ left_handle, right_handle });
            if (node.tag == .minkowski) {
                try checkEstimatedVertices(vm, dag.nameOf(node), &.{ kernel.numVerts(left_handle), kernel.numVerts(right_handle) }, config);
            }
            const result = switch (node.tag) {
                .union_op => kernel.boolean(left_handle, right_handle, .union_op),
                .difference_op => kernel.boolean(left_handle, right_handle, .difference_op),
                .intersection_op => kernel.boolean(left_handle, right_handle, .intersection_op),
                .minkowski => kernel.minkowski(left_handle, right_handle),
                else => unreachable,
            } orelse return vm.kernelFailed(dag.nameOf(node));
            try v_stack.pushOwned(.{ .geometry = maybeSimplify(config, result) });
        },
        .translate, .rotate, .scale, .mirror => {
            const target = v_stack.pop();
            defer v_stack.release(target);
            const solid = try geometryOf(target);
            try vm.requireFeature(solid.engine, .transform);
            const p = b.getTranslatePayload(node); // All share same struct layout
            try pushSolid(vm, v_stack, node.tag, switch (node.tag) {
                .translate => kernel.translate(solid, p.x, p.y, p.z),
                .rotate => kernel.rotate(solid, p.x, p.y, p.z),
                .scale => kernel.scale(solid, p.x, p.y, p.z),
                .mirror => kernel.mirror(solid, p.x, p.y, p.z),
                else => unreachable,
            });
        },
        .transform_matrix => {
            const target = v_stack.pop();
            defer v_stack.release(target);
            const p = b.getTransformPayload(node);
            const solid = try geometryOf(target);
            try vm.requireFeature(solid.engine, .transform);
            try pushSolid(vm, v_stack, node.tag, kernel.transformMatrix(solid, b.numbers.items[p.num_idx..][0..12].*));
        },
        .trim_by_plane => {
            const target = v_stack.pop();
            defer v_stack.release(target);
            const p = b.getTrimByPlanePayload(node);
            const solid = try geometryOf(target);
            try vm.requireFeature(solid.engine, .trim_by_plane);
            if (kernel.hasCurvedFaces(solid)) try vm.requireFeature(solid.engine, .curved_boolean);
            try pushSolid(vm, v_stack, node.tag, kernel.trimByPlane(solid, p.nx, p.ny, p.nz, p.offset));
        },
        .erode => {
            const target = v_stack.pop();
            defer v_stack.release(target);
            const p = b.getErodePayload(node);
            const solid = try geometryOf(target);
            try vm.requireFeature(solid.engine, .minkowski);
            // As a Minkowski sum is, which it is made with: unchecked, a cube shrunk with
            // segments: 2048 took gigabytes before the finished mesh could be counted
            try checkVertexLimit(vm, dag.nameOf(node), kernel.erodeVertices(solid, p.segments), config, true);
            try v_stack.pushOwned(.{ .geometry = kernel.erode(solid, p.radius, p.segments) orelse return vm.kernelFailed(dag.nameOf(node)) });
        },
        .hull => {
            const target = v_stack.pop();
            defer v_stack.release(target);
            const solid = try geometryOf(target);
            try requireFlatOrCurvedHull(vm, solid);
            const result = kernel.hull(solid) orelse return kernelFailed(vm, node.tag);
            try v_stack.pushOwned(.{ .geometry = maybeSimplify(config, result) });
        },
        else => unreachable,
    }
}

/// A name or a material on a Solid or a Sketch. A Solid's material goes into its mesh (its
/// triangles' slot); a name, and a Sketch's material, are the parts list's and a drawing's
/// alone (exporters/parts.zig reads them from the graph), so the shape is its operand's, in a
/// handle of its own (the result cache owns each node's).
fn executeLabel(vm: *VM, v_stack: *IntermediateStack, node: dag.DAGNode) !void {
    const target = v_stack.pop();
    defer v_stack.release(target);
    switch (target.value) {
        .geometry => |solid| {
            if (node.tag == .set_material) {
                const p = vm.dag_builder.getMaterialPayload(node);
                return pushSolid(vm, v_stack, node.tag, kernel.setMaterial(solid, p.material_id));
            }
            try pushSolid(vm, v_stack, node.tag, kernel.clone(solid));
        },
        .cross_section => |sketch| try pushSketch(vm, v_stack, node.tag, kernel.cloneCrossSection(sketch)),
        else => return error.RuntimeError,
    }
}

/// A solid swept from sketches: extruded, revolved or lofted.
fn executeSweep(vm: *VM, v_stack: *IntermediateStack, node: dag.DAGNode, config: EngineConfig) !void {
    const b = &vm.dag_builder;
    switch (node.tag) {
        .extrude => {
            const target = v_stack.pop();
            defer v_stack.release(target);
            const p = b.getExtrudePayload(node);
            const profile = try crossSectionOf(target);
            try vm.requireFeature(profile.engine, .extrude);
            if (p.twist_degrees != 0) try vm.requireFeature(profile.engine, .extrude_twist);
            if (p.scale_x != 1 or p.scale_y != 1) try vm.requireFeature(profile.engine, .extrude_scale);
            // A copy of the profile at the bottom, the top and each slice between.
            try checkEstimatedVertices(vm, dag.nameOf(node), &.{ kernel.crossSectionNumVerts(profile), @as(usize, @intCast(@max(p.slices, 0))) + 2 }, config);
            try pushSolid(vm, v_stack, node.tag, kernel.extrude(profile, p.height, p.slices, p.twist_degrees, p.scale_x, p.scale_y));
        },
        .revolve => {
            const target = v_stack.pop();
            defer v_stack.release(target);
            const p = b.getRevolvePayload(node);
            const profile = try crossSectionOf(target);
            try vm.requireFeature(profile.engine, .revolve);
            // A copy of the profile per segment, and one more to close a partial turn.
            try checkEstimatedVertices(vm, dag.nameOf(node), &.{ kernel.crossSectionNumVerts(profile), @as(usize, @intCast(@max(p.segments, 0))) + 1 }, config);
            try pushSolid(vm, v_stack, node.tag, kernel.revolve(profile, p.segments, p.degrees));
        },
        .loft => {
            const top = v_stack.pop();
            defer v_stack.release(top);
            const base = v_stack.pop();
            defer v_stack.release(base);
            const top_cs = try crossSectionOf(top);
            const base_cs = try crossSectionOf(base);
            try vm.requireSameEngine(base_cs.engine, top_cs.engine);
            try vm.requireFeature(base_cs.engine, .loft);
            const p = b.getLoftPayload(node);
            // Two convex profiles' loft is their hull, exact; a hull would fill a concave
            // one in, so it is the ruled surface between them
            const convex = kernel.crossSectionIsConvex(base_cs) != false and kernel.crossSectionIsConvex(top_cs) != false;
            const solid = if (convex) kernel.loft(config.engine, vm.allocator, base_cs, top_cs, p.height) else try ruledLoft(vm, config, base_cs, top_cs, p.height);
            try pushSolid(vm, v_stack, node.tag, solid);
        },
        else => unreachable,
    }
}

/// The loft of profiles of which one is concave, or of several outlines or with holes:
/// core/loft.zig's ruled surface between each pair of their contours (`loft.match`), as a
/// polyhedron, folded by how deep the pair nests: the outlines united, less the holes, with
/// the islands in them added back, so a hole runs through.
fn ruledLoft(vm: *VM, config: EngineConfig, base: geom.CrossSectionHandle, top: geom.CrossSectionHandle, height: f64) !?geom.GeometryHandle {
    try vm.requireFeature(base.engine, .sketch_contours);
    const base_outlines = kernel.crossSectionContours(vm.allocator, base) orelse return kernelFailed(vm, .loft);
    defer base_outlines.deinit(vm.allocator);
    const top_outlines = kernel.crossSectionContours(vm.allocator, top) orelse return kernelFailed(vm, .loft);
    defer top_outlines.deinit(vm.allocator);
    const base_rings = try ringsOf(vm.allocator, base_outlines);
    defer vm.allocator.free(base_rings);
    const top_rings = try ringsOf(vm.allocator, top_outlines);
    defer vm.allocator.free(top_rings);
    var mismatch: loft_mod.Mismatch = undefined;
    const pairs = loft_mod.match(vm.allocator, base_rings, top_rings, &mismatch) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Mismatch => return vm.fail(.ValueError, "loft joins each outline and hole of one profile to one of the other, and the base has {d} {s} where the top has {d}", .{ mismatch.base, depthName(mismatch.depth), mismatch.top }),
    };
    defer vm.allocator.free(pairs);
    if (pairs.len == 0) return vm.fail(.ValueError, "loft: an empty sketch has no outline to loft", .{});
    var region: ?geom.GeometryHandle = null;
    errdefer if (region) |r| kernel.destruct(r);
    for (pairs) |pair| {
        const mesh = loft_mod.ruled(vm.allocator, base_rings[pair.base], top_rings[pair.top], height) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Degenerate, error.SelfIntersecting => return vm.fail(.GeometryError, "loft: the profiles' outlines can't be joined (one has no area, crosses itself, or the height is 0)", .{}),
        };
        defer mesh.deinit(vm.allocator);
        try requireInRange(vm, .loft, coordinatesOf(mesh.points));
        const solid = kernel.polyhedron(&config, vm.allocator, mesh.points, mesh.triangles) orelse return kernelFailed(vm, .loft);
        const so_far = region orelse {
            region = solid;
            continue;
        };
        defer kernel.destruct(so_far);
        defer kernel.destruct(solid);
        region = null;
        region = kernel.boolean(so_far, solid, if (pair.depth % 2 == 1) .difference_op else .union_op) orelse return kernelFailed(vm, .loft);
    }
    return region;
}

/// The points of each of `contours`, in their order; the slice is owned by `allocator`.
fn ringsOf(allocator: std.mem.Allocator, contours: geom.Contours) ![]const []const [2]f64 {
    const rings = try allocator.alloc([]const [2]f64, contours.count());
    for (rings, 0..) |*ring, i| ring.* = contours.contour(i);
    return rings;
}

/// What a profile's contours at `depth` are, many of them: outlines, holes in them, islands.
fn depthName(depth: u32) []const u8 {
    return switch (depth) {
        0 => "outlines",
        1 => "holes",
        else => if (depth % 2 == 0) "islands in holes" else "holes in islands",
    };
}

/// A sketch made from a solid (a slice, a projection) or from sketches.
fn executeSketchOp(vm: *VM, v_stack: *IntermediateStack, node: dag.DAGNode) !void {
    const b = &vm.dag_builder;
    switch (node.tag) {
        .slice_op => {
            const target = v_stack.pop();
            defer v_stack.release(target);
            const p = b.getSlicePayload(node);
            const solid = try geometryOf(target);
            try vm.requireFeature(solid.engine, .slice);
            try pushSketch(vm, v_stack, node.tag, kernel.slice(solid, p.height));
        },
        .project_op => {
            const target = v_stack.pop();
            defer v_stack.release(target);
            const solid = try geometryOf(target);
            try vm.requireFeature(solid.engine, .project);
            try pushSketch(vm, v_stack, node.tag, kernel.project(solid));
        },
        .offset => {
            const target = v_stack.pop();
            defer v_stack.release(target);
            const p = b.getOffsetPayload(node);
            const sketch = try crossSectionOf(target);
            try vm.requireFeature(sketch.engine, .offset);
            try pushSketch(vm, v_stack, node.tag, kernel.offset(sketch, p.delta, p.join_type, p.segments, p.miter_limit));
        },
        .cs_transform => {
            const target = v_stack.pop();
            defer v_stack.release(target);
            const p = b.getTransformPayload(node);
            const sketch = try crossSectionOf(target);
            try vm.requireFeature(sketch.engine, .transform);
            try pushSketch(vm, v_stack, node.tag, kernel.crossSectionTransform(sketch, b.numbers.items[p.num_idx..][0..6].*));
        },
        .cs_union_op, .cs_difference_op, .cs_intersection_op => {
            const right = v_stack.pop();
            defer v_stack.release(right);
            const left = v_stack.pop();
            defer v_stack.release(left);
            const left_handle = try crossSectionOf(left);
            const right_handle = try crossSectionOf(right);
            try vm.requireSameEngine(left_handle.engine, right_handle.engine);
            try vm.requireFeature(left_handle.engine, .sketch_boolean);
            const op: kernel.BooleanOp = switch (node.tag) {
                .cs_union_op => .union_op,
                .cs_difference_op => .difference_op,
                .cs_intersection_op => .intersection_op,
                else => unreachable,
            };
            try pushSketch(vm, v_stack, node.tag, kernel.crossSectionBoolean(left_handle, right_handle, op));
        },
        else => unreachable,
    }
}

/// The hull of the `count` sketches on top of `v_stack` (popped and released here).
fn executeSketchHull(vm: *VM, v_stack: *IntermediateStack, tag: dag.DAGTag, count: usize) !void {
    const entries = try vm.allocator.alloc(StackEntry, count);
    defer vm.allocator.free(entries);
    // Popped last first, so they keep their order
    var i: usize = count;
    while (i > 0) {
        i -= 1;
        entries[i] = v_stack.pop();
    }
    defer for (entries) |e| v_stack.release(e);

    const sketches = try vm.allocator.alloc(geom.CrossSectionHandle, count);
    defer vm.allocator.free(sketches);
    for (entries, sketches) |e, *cs| {
        cs.* = try crossSectionOf(e);
        try vm.requireSameEngine(sketches[0].engine, cs.engine);
    }
    // Arcs too: both engines hull a sketch with arcs (the B-Rep engine exactly, the mesh
    // engine its circles' segments)
    try vm.requireFeature(sketches[0].engine, .sketch_hull);
    try pushSketch(vm, v_stack, tag, kernel.crossSectionHull(vm.allocator, sketches));
}

/// What the first operand of `node` was counted as when it was cached (VM.cached_sizes), or a
/// concrete leaf's mesh; 0 for one not counted.
fn operandBytes(vm: *VM, node: dag.DAGNode) usize {
    const operands = vm.dag_builder.operandsOf(node);
    if (operands.len == 0) return 0;
    const operand = vm.dag_builder.nodes.items[operands[0]];
    if (operand.tag == .concrete) return vm.dag_builder.concrete_leaves.items[operand.data].bytes;
    return vm.cached_sizes.get(vm.dag_builder.node_hashes.items[operands[0]]) orelse 0;
}

/// Moves the fresh result on top of `v_stack` into its cache, once checked. A borrowed
/// one (a concrete leaf) already has an owner.
fn cacheResult(vm: *VM, v_stack: *IntermediateStack, node: dag.DAGNode, node_hash: u64, config: EngineConfig) !void {
    const tag = node.tag;
    const top = &v_stack.handles.items[v_stack.handles.items.len - 1];
    if (!top.owned) return;
    switch (top.value) {
        .geometry => |solid| {
            // Every freshly computed solid is checked here, once: an invalid mesh (e.g. a
            // non-manifold polyhedron) is an error, not an empty export later. A moved
            // solid is its operand's, already checked (isPureTransform). On error the
            // result is still owned, so the evaluator's errdefer destroys it.
            if (!isPureTransform(tag)) {
                if (kernel.problem(solid)) |reason| {
                    // Stopped as it was evaluated: the run's end, not an invalid result
                    if (vm.interrupt.requested()) return vm.stoppedInKernel();
                    return vm.fail(.GeometryError, error_kind.INVALID_RESULT_FMT, .{ dag.nameOf(node), reason });
                }
                try checkVertexLimit(vm, dag.nameOf(node), kernel.numVerts(solid), config, false);
            }
            // Ownership moves to the cache only once the put succeeds.
            try vm.dag_cache.put(vm.allocator, node_hash, solid);
            top.owned = false;
            // A Manifold solid moved shares its operand's mesh until something reads it (a
            // boolean, a measure, an export), and holds a copy from then on: asking its size
            // would make that copy now, so it is counted as its operand's, which it will be.
            // One never read, in a chain of moves, is counted so until a collection drops it.
            const lazy = solid.engine == .manifold and isPureTransform(tag);
            try vm.countCached(node_hash, if (lazy) operandBytes(vm, node) else kernel.byteSize(solid));
        },
        .cross_section => |sketch| {
            // A sketch is within the vertex limit as a solid is: it had none, so nothing
            // but memory stopped one of any size
            if (!isPureTransform(tag)) try checkVertexLimit(vm, dag.nameOf(node), kernel.crossSectionNumVerts(sketch), config, false);
            try vm.cs_cache.put(vm.allocator, node_hash, sketch);
            top.owned = false;
            try vm.countCached(node_hash, kernel.crossSectionByteSize(sketch));
        },
        .array => return,
    }
    // A result that takes the model past the memory limit is refused, and not kept: a
    // script that rescues the error holds what it held before
    vm.results_built += 1;
    vm.requireGeometryBudget(dag.nameOf(node)) catch |err| {
        vm.dropResult(node_hash);
        return err;
    };
}

/// Returns a geometry handle BORROWED from vm.dag_cache (the cache owns it and the
/// GC evicts it once no ObjGeometry references the node). Callers that keep the
/// handle beyond the current operation must kernel.clone it.
pub fn evaluateDAG(vm: *VM, root_node_idx: dag.DAGNodeIndex) anyerror!geom.GeometryHandle {
    const final_val = try evaluateInternal(vm, root_node_idx);
    // A sketch's result is the cs_cache's, like a solid's is the dag_cache's.
    if (final_val == .cross_section) return error.RuntimeError;
    return final_val.geometry;
}

/// Returns a cross-section handle BORROWED from vm.cs_cache, as evaluateDAG's is from
/// vm.dag_cache.
pub fn evaluateCrossSectionDAG(vm: *VM, root_node_idx: dag.DAGNodeIndex) anyerror!geom.CrossSectionHandle {
    const final_val = try evaluateInternal(vm, root_node_idx);
    // A geometry result is owned by vm.dag_cache; leave it there (freeing it here
    // would leave a dangling cache entry).
    if (final_val == .geometry) return error.RuntimeError;
    return final_val.cross_section;
}

/// Takes ownership of `handle` (a fresh, uncached result) and returns the
/// handle to keep: either the same one or a simplified replacement.
inline fn maybeSimplify(config: EngineConfig, handle: geom.GeometryHandle) geom.GeometryHandle {
    if (handle.engine == .manifold and config.manifold.simplify_coplanar) {
        const simplified = kernel.simplify(handle, config.tolerance) orelse return handle;
        kernel.destruct(handle);
        return simplified;
    }
    return handle;
}
