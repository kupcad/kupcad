//! What a user is told of a mesh that is not the part's (`kernel.meshFlaw`): a file is refused
//! with the part named and the engine's reason, or written with a warning; a preview is shown
//! with one. The flaws are set on the meshes of sound parts, but for one script whose wall no
//! mesh keeps (`TOO_THIN`).

const std = @import("std");
const testing = std.testing;
const api = @import("../api.zig");
const kernel = @import("../kernel/kernel.zig");
const geom = @import("../core/geometry_handle.zig");
const brep = @import("../kernel/engines/brep/driver.zig");
const model_mod = @import("model.zig");
const support = @import("../test_support.zig");
const VM = @import("../vm/vm.zig").VM;

const TWO_PARTS =
    \\CAD.config(engine: "brep")
    \\[cube(2).named("lid"), cube(3).named("box").translate(x: 9), cube(3).named("box").translate(x: 19)]
;
/// A disc of radius 1000 with a square hole whose corners come within 0.004 of its rim, turned
/// about an axis beside it, at a resolution of three segments: the rim's chords, eight times
/// doubled, still cut the corners off.
const THIN_WALL =
    \\CAD.config(engine: "brep", resolution: { segments: 3 })
    \\hole = polygon([[940.154344, 340.737156], [-340.737156, 940.154344], [-940.154344, -340.737156], [340.737156, -940.154344]])
    \\bad = (circle(r: 1000) - hole).translate(x: 3000).revolve
    \\
;
pub const TOO_THIN = THIN_WALL ++ "bad.named(\"shell\")";
/// The same without a name, third of four such parts.
const TOO_THIN_THIRD = THIN_WALL ++ "[cube(2), cube(3).translate(x: 9), bad, cube(5).translate(x: 30)]";
/// The same at 512 segments, whose preview is a picture of bounded size.
const TOO_THIN_FINE =
    \\CAD.config(engine: "brep", resolution: { segments: 512 })
    \\hole = polygon([[940.154344, 340.737156], [-340.737156, 940.154344], [-940.154344, -340.737156], [340.737156, -940.154344]])
    \\(circle(r: 1000) - hole).translate(x: 3000).revolve.named("shell")
;
/// Every format whose writer takes the kernel's mesh a part at a time.
const FORMATS = [_]api.ExportFormat{ .obj, .glb, .gltf };

/// Sets `flaw` on the meshes of the model's Solids from the `from`th on.
fn mark(vm: *VM, from: usize, flaw: geom.MeshFlaw) !void {
    var model = try model_mod.collectModel(testing.allocator, vm);
    defer model.deinit(testing.allocator);
    for (model.solids.items[from..]) |solid| try markOne(try vm.ensureConcrete(solid), flaw);
}

/// Sets `flaw` on the mesh of one part.
fn markOne(handle: geom.GeometryHandle, flaw: geom.MeshFlaw) !void {
    const mesh = kernel.getMesh(testing.allocator, handle) orelse return error.NoMesh;
    testing.allocator.free(mesh.vert_props);
    testing.allocator.free(mesh.tri_verts);
    const kept = &@as(*brep.BrepSolid, @ptrCast(@alignCast(handle.ptr))).mesh.?;
    switch (flaw) {
        .face_unmeshed => kept.faces[1].status = .failed,
        .walls_off => kept.walls_off = .{ .faces = .{ .of(0), .of(1) }, .what = .crossing, .off = 1, .allowed = 0.1 },
        .gap_off => kept.walls_off = .{ .faces = .{ .of(0), .of(1) }, .what = .gap, .off = 1, .allowed = 0.1 },
        .sliver_flat => kept.faces[1].spikes_pruned = true,
    }
    try testing.expectEqual(@as(?geom.MeshFlaw, flaw), kernel.meshFlaw(handle));
}

test "mesh flaws: a part whose mesh is a picture only is no file's: the export is refused, the part named with the reason" {
    for (FORMATS) |format| for ([_]geom.MeshFlaw{ .face_unmeshed, .walls_off }) |flaw| {
        errdefer std.debug.print("{t}, {t}\n", .{ format, flaw });
        var vm = try support.initVm();
        defer vm.deinit();
        try testing.expectEqual(.ok, try support.runOn(&vm, TWO_PARTS));
        try mark(&vm, 1, flaw);
        try testing.expectError(error.RuntimeError, api.exportModelFromVm(testing.allocator, &vm, format, .{}));
        const why = vm.last_error orelse return error.NoReason;
        try testing.expect(std.mem.startsWith(u8, why, "GeometryError: the mesh of box failed: "));
        try testing.expect(std.mem.indexOf(u8, why, if (flaw == .walls_off) "too thin to mesh" else "is not simple") != null);
    };
}

test "mesh flaws: a file whose mesh holds a sliver flat, or a gap off its width, is written with a warning, once a part" {
    const expected = support.expectWarnings();
    defer expected.restore();
    for (FORMATS) |format| for ([_]geom.MeshFlaw{ .sliver_flat, .gap_off }) |flaw| {
        errdefer std.debug.print("{t}, {t}\n", .{ format, flaw });
        var vm = try support.initVm();
        defer vm.deinit();
        try testing.expectEqual(.ok, try support.runOn(&vm, TWO_PARTS));
        try mark(&vm, 1, flaw);
        const bytes = try api.exportModelFromVm(testing.allocator, &vm, format, .{});
        testing.allocator.free(bytes);
        try testing.expectEqual(@as(usize, 1), vm.report.warnings.items.len);
        try testing.expectEqualStrings(if (flaw == .gap_off) "part box: a gap between two faces is too narrow for its mesh, and is narrower still in it" else "part box: a sliver of a face is thinner than the finest mesh tells, and is flat in it", vm.report.warnings.items[0].message);
    };
}

test "mesh flaws: a measure from the mesh answers where a gap is off, and refuses where a wall is" {
    for ([_]geom.MeshFlaw{ .gap_off, .walls_off }) |flaw| {
        errdefer std.debug.print("{t}\n", .{flaw});
        var vm = try support.initVm();
        defer vm.deinit();
        try testing.expectEqual(.ok, try support.runOn(&vm, TWO_PARTS));
        try mark(&vm, 0, flaw);
        var model = try model_mod.collectModel(testing.allocator, &vm);
        defer model.deinit(testing.allocator);
        const lid = try vm.ensureConcrete(model.solids.items[0]);
        const box = try vm.ensureConcrete(model.solids.items[1]);
        const gap = kernel.minGap(lid, box, 100);
        if (flaw == .gap_off) try testing.expectApproxEqAbs(@as(f64, 7), gap, 1e-6) else try testing.expect(std.math.isNan(gap));
    }
}

test "mesh flaws: an STL and a 3MF of one part tell of it too" {
    const expected = support.expectWarnings();
    defer expected.restore();
    for ([_]api.ExportFormat{ .stl, .@"3mf" }) |format| for ([_]geom.MeshFlaw{ .walls_off, .gap_off, .sliver_flat }) |flaw| {
        errdefer std.debug.print("{t}, {t}\n", .{ format, flaw });
        var vm = try support.initVm();
        defer vm.deinit();
        try testing.expectEqual(.ok, try support.runOn(&vm, "CAD.config(engine: \"brep\")\ncube(2).named(\"lid\")"));
        try mark(&vm, 0, flaw);
        if (flaw.refuses()) {
            try testing.expectError(error.RuntimeError, api.exportModelFromVm(testing.allocator, &vm, format, .{}));
            try testing.expect(std.mem.indexOf(u8, vm.last_error.?, "too thin to mesh") != null);
        } else {
            testing.allocator.free(try api.exportModelFromVm(testing.allocator, &vm, format, .{}));
            try testing.expectEqual(@as(usize, 1), vm.report.warnings.items.len);
            try testing.expect(std.mem.startsWith(u8, vm.report.warnings.items[0].message, "part lid: "));
        }
    };
}

test "mesh flaws: a sound part, and a mesh engine's, have none" {
    for ([_][]const u8{ "brep", "manifold" }) |engine| {
        const source = try testing.allocator.print("CAD.config(engine: \"{s}\")\ncylinder(r: 2, h: 5)", .{engine});
        defer testing.allocator.free(source);
        var vm = try support.initVm();
        defer vm.deinit();
        try testing.expectEqual(.ok, try support.runOn(&vm, source));
        testing.allocator.free(try api.exportModelFromVm(testing.allocator, &vm, .stl, .{}));
        try testing.expectEqual(@as(usize, 0), vm.report.warnings.items.len);
    }
}

test "mesh flaws: a script whose wall no mesh keeps is previewed with a warning, and refused as a file with the part named" {
    const expected = support.expectWarnings();
    defer expected.restore();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const bytes = try api.previewScript(testing.allocator, testing.io, TOO_THIN, .{});
    defer testing.allocator.free(bytes);
    const header = (try support.readFrame(arena.allocator(), bytes)).header;
    try testing.expect(header.@"error" == null);
    try testing.expectEqual(@as(usize, 1), header.parts.len);
    try testing.expectEqual(@as(usize, 1), header.warnings.len);
    try testing.expect(std.mem.startsWith(u8, header.warnings[0].message, "part shell: a wall or a gap is too thin for its mesh"));

    var vm = try support.initVm();
    defer vm.deinit();
    try testing.expectEqual(.ok, try support.runOn(&vm, TOO_THIN));
    try testing.expectError(error.RuntimeError, api.exportModelFromVm(testing.allocator, &vm, .stl, .{}));
    const why = vm.last_error orelse return error.NoReason;
    try testing.expect(std.mem.startsWith(u8, why, "GeometryError: the mesh of shell failed: "));
    try testing.expect(std.mem.indexOf(u8, why, "too thin to mesh") != null);
}

test "mesh flaws: a part without a name is refused by the one name in every format and in a file of its own" {
    for ([_]?api.ExportFormat{ .obj, .glb, .@"3mf", null }) |format| {
        errdefer std.debug.print("{?t}\n", .{format});
        var vm = try support.initVm();
        defer vm.deinit();
        try testing.expectEqual(.ok, try support.runOn(&vm, TOO_THIN_THIRD));
        // null: each part to its own file
        if (format) |f| {
            try testing.expectError(error.RuntimeError, api.exportModelFromVm(testing.allocator, &vm, f, .{}));
        } else for ([_]api.ExportFormat{ .stl, .@"3mf" }) |f| try testing.expectError(error.RuntimeError, api.exportPartsFromVm(testing.allocator, &vm, f, .{}));
        const why = vm.last_error orelse return error.NoReason;
        errdefer std.debug.print("{s}\n", .{why});
        try testing.expect(std.mem.startsWith(u8, why, "GeometryError: the mesh of part_3 failed: "));
    }
}

test "mesh flaws: a part the mesher gives no mesh of at all is the one named, not a flawed one after it" {
    for (FORMATS) |format| {
        errdefer std.debug.print("{t}\n", .{format});
        var vm = try support.initVm();
        defer vm.deinit();
        try testing.expectEqual(.ok, try support.runOn(&vm, TWO_PARTS));
        try mark(&vm, 1, .walls_off);
        var model = try model_mod.collectModel(testing.allocator, &vm);
        defer model.deinit(testing.allocator);
        const lid = @as(*brep.BrepSolid, @ptrCast(@alignCast((try vm.ensureConcrete(model.solids.items[0])).ptr)));
        // A walk round the first face never comes back to where it began
        const second = lid.body.coedge(lid.body.loops.items[0].first).next;
        const back = &lid.body.coedges.items[@backingInt(lid.body.coedge(second).next)].next;
        const kept = back.*;
        back.* = second;
        defer back.* = kept;
        try testing.expect(lid.mesh == null);
        try testing.expectError(error.RuntimeError, api.exportModelFromVm(testing.allocator, &vm, format, .{}));
        const why = vm.last_error orelse return error.NoReason;
        errdefer std.debug.print("{s}\n", .{why});
        try testing.expect(std.mem.startsWith(u8, why, "GeometryError: the mesh of lid failed: "));
    }
}

test "mesh flaws: a preview the mesher gives no mesh of names that part, not one before it whose picture is shown" {
    var vm = try support.initVm();
    defer vm.deinit();
    try testing.expectEqual(.ok, try support.runOn(&vm, TWO_PARTS));
    var model = try model_mod.collectModel(testing.allocator, &vm);
    defer model.deinit(testing.allocator);
    // The last part cut off its first loop, and a crossing set on the two before it, which an
    // export refuses and a preview shows
    const handle = try vm.ensureConcrete(model.solids.items[2]);
    const last = @as(*brep.BrepSolid, @ptrCast(@alignCast(handle.ptr)));
    const second = last.body.coedge(last.body.loops.items[0].first).next;
    const back = &last.body.coedges.items[@backingInt(last.body.coedge(second).next)].next;
    const kept = back.*;
    for (model.solids.items[0..2]) |solid| try markOne(try vm.ensureConcrete(solid), .walls_off);
    back.* = second;
    defer back.* = kept;
    try testing.expectError(error.RuntimeError, api.exportModelFromVm(testing.allocator, &vm, .glb, .{ .preview = true }));
    const why = vm.last_error orelse return error.NoReason;
    errdefer std.debug.print("{s}\n", .{why});
    try testing.expect(std.mem.startsWith(u8, why, "GeometryError: the mesh of box_2 failed: "));
}

test "mesh flaws: a picture of bounded size tells of its own crossing, and what an export does" {
    const expected = support.expectWarnings();
    defer expected.restore();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const bytes = try api.previewScript(testing.allocator, testing.io, TOO_THIN_FINE, .{});
    defer testing.allocator.free(bytes);
    const header = (try support.readFrame(arena.allocator(), bytes)).header;
    try testing.expect(header.parts[0].provisional);
    try testing.expectEqual(@as(usize, 1), header.warnings.len);
    errdefer std.debug.print("{s}\n", .{header.warnings[0].message});
    try testing.expect(std.mem.startsWith(u8, header.warnings[0].message, "part shell: a wall or a gap is too thin for its mesh"));
    try testing.expect(std.mem.endsWith(u8, header.warnings[0].message, "; an export meshes it finer, and refuses the part where that does not help)"));
}
