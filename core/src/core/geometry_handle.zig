//! The types shared by both geometry engines and the code above them: `EngineType`, the
//! engine-tagged `GeometryHandle` and `CrossSectionHandle`, `DAGNodeIndex`, and plain
//! results such as `BoundingBox`, `Mesh` and `RayHit`.

const std = @import("std");

/// A node of the geometry graph (`vm/dag.zig`): what a Solid or a Sketch holds until it is
/// evaluated.
pub const DAGNodeIndex = u32;

pub const EngineType = enum {
    manifold,
    brep_native,

    /// What scripts call the engine (`CAD.config(engine: :brep)`).
    pub fn scriptName(self: EngineType) []const u8 {
        return switch (self) {
            .manifold => "manifold",
            .brep_native => "brep",
        };
    }

    pub fn fromScriptName(name: []const u8) ?EngineType {
        for (std.enums.values(EngineType)) |engine| {
            if (std.mem.eql(u8, name, engine.scriptName())) return engine;
        }
        return null;
    }
};

/// A safe, tagged wrapper around C++ opaque pointers.
pub const GeometryHandle = struct {
    engine: EngineType,
    ptr: *anyopaque,
};

pub const CrossSectionHandle = struct {
    engine: EngineType,
    ptr: *anyopaque,
};

pub const Rect2D = struct {
    min: [2]f64,
    max: [2]f64,
};

/// A sketch's outlines as closed polylines: `points` holds every contour's vertices in turn
/// and `starts` where each begins, with the end after the last (one more entry than
/// contours). Outer contours run counter-clockwise, holes clockwise.
/// An edge of a contour that an engine keeps as an arc: from the edge's first point to its
/// next along the circle about `center`, counter-clockwise when `ccw`, over `angle` radians.
pub const ContourArc = struct {
    center: [2]f64,
    radius: f64,
    ccw: bool,
    angle: f64,
};

pub const Contours = struct {
    points: [][2]f64,
    starts: []u32,
    /// Per edge (from point `i` to the next of its contour), the arc it runs along, when the
    /// engine keeps arcs (`kernel.crossSectionOutlines` on the B-Rep engine); empty when
    /// every edge is a chord.
    arcs: []?ContourArc = &.{},

    pub fn count(self: Contours) usize {
        return self.starts.len - 1;
    }

    pub fn contour(self: Contours, i: usize) [][2]f64 {
        return self.points[self.starts[i]..self.starts[i + 1]];
    }

    /// The arcs of contour `i`'s edges; empty when the engine keeps none.
    pub fn arcsOf(self: Contours, i: usize) []const ?ContourArc {
        if (self.arcs.len == 0) return &.{};
        return self.arcs[self.starts[i]..self.starts[i + 1]];
    }

    pub fn deinit(self: Contours, allocator: std.mem.Allocator) void {
        allocator.free(self.points);
        allocator.free(self.starts);
        allocator.free(self.arcs);
    }
};

/// Where a solid balances at a uniform density (`kernel.centerOfMass`). A point that is no finite
/// number is past the largest one.
pub const CenterOfMass = union(enum) {
    point: [3]f64,
    /// It encloses none, so it balances nowhere.
    no_volume,
    /// The kernel could not tell, its reason kept (`kernel.takeFailure`).
    failed,
};

pub const BoundingBox = struct {
    min: [3]f64,
    max: [3]f64,

    /// The extent along each axis, never negative (an empty box's is 0). Each reader
    /// subtracted the corners itself, one of them clamping.
    pub fn size(self: BoundingBox) [3]f64 {
        var s: [3]f64 = undefined;
        for (&s, self.min, self.max) |*out, lo, hi| out.* = @max(0.0, hi - lo);
        return s;
    }
};

pub const FaceHandle = struct {
    index: u32,
    normal: [3]f64,
    centroid: [3]f64,
};

pub const Mesh = struct {
    vert_props: []f32,
    tri_verts: []u32,
    num_prop: usize,
    /// A preview mesh cut short of the part's resolution by the engine's preview budget
    /// (`kernel.getPreviewMesh` on the B-Rep engine): a picture, not the part's mesh.
    provisional: bool = false,
};

/// What is wrong with the mesh an engine has at hand for a part (`kernel.meshFlaw`).
pub const MeshFlaw = enum {
    /// A face the engine could not mesh, filled roughly for the picture.
    face_unmeshed,
    /// Two faces near each other whose meshes cross, or whose wall has not its thickness, at the
    /// finest the engine goes: too thin for its chords.
    walls_off,
    /// The gap between two faces near each other is narrower than the part's at the finest the engine
    /// goes; every wall is the part's.
    gap_off,
    /// A part of a face thinner than its chords at the finest, flat in the mesh.
    sliver_flat,

    /// Whether the mesh is a picture only: no file, measure or count takes it.
    pub fn refuses(self: MeshFlaw) bool {
        return switch (self) {
            .face_unmeshed, .walls_off => true,
            .gap_off, .sliver_flat => false,
        };
    }

    /// What it is, for the part's author: "part x: ...".
    pub fn describe(self: MeshFlaw) []const u8 {
        return switch (self) {
            .face_unmeshed => "a face could not be meshed at its resolution",
            .walls_off => "a wall or a gap is too thin for its mesh, whose two sides cross or lose the wall's thickness",
            .gap_off => "a gap between two faces is too narrow for its mesh, and is narrower still in it",
            .sliver_flat => "a sliver of a face is thinner than the finest mesh tells, and is flat in it",
        };
    }
};

/// A mesh with, for each vertex, the vertex of the surface it is: itself, or for a vertex
/// the engine split where its properties change (a red face meeting a blue one; a mesh
/// vertex has one set), the first of its copies. What a file judged by its indices needs
/// (3MF: each edge on two triangles), where a material is the triangle's. Owned by the
/// allocator the engine was given.
pub const MergedMesh = struct {
    mesh: Mesh,
    merge: []u32,

    pub fn deinit(self: MergedMesh, allocator: std.mem.Allocator) void {
        allocator.free(self.mesh.vert_props);
        allocator.free(self.mesh.tri_verts);
        allocator.free(self.merge);
    }
};

pub const RayHit = struct {
    distance: f64,
    position: [3]f64,
    normal: [3]f64,
    /// +1 where the ray enters the solid, -1 where it leaves: summed along the ray, how much
    /// deeper inside its end is than its origin. A ray grazing a vertex or an edge can meet
    /// a +1 and a -1 at the same distance, which cancel.
    crossing: i32,
};
