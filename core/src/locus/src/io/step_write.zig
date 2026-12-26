//! The STEP writer (AP214, docs/architecture.md §7.9): one `MANIFOLD_SOLID_BREP` per
//! outer shell of each solid body (a body of two pieces is two solids), a `BREP_WITH_VOIDS`
//! for a body of one outer shell and voids (each void written as the cavity's own closed
//! shell, reversed, under an `ORIENTED_CLOSED_SHELL` of orientation `.F.`, ISO 10303-42's
//! form; a body of several outer shells and voids is refused: which shell holds each void
//! is a query, `decompose`'s, which an io module does not make, so its parts are written
//! instead), its vertices and edges written once, every curve and surface as its own
//! STEP entity (a plane as `PLANE`, a circle as `CIRCLE`, …) in Part 42's parameterization,
//! which is Locus's own but for a lemon's torus (`writeSurface`), and every number at full `f64` precision (the shortest text that
//! reads back to the same double, never rounded). The file's uncertainty is the checker's
//! allowance, what a vertex may lie off its edge's curve by and the body still be valid:
//! the largest intersection tolerance of the bodies and the exchange error bound (their
//! largest gap, the frames' skew and the coordinates' rounding); a reader that takes the
//! zone alone finds valid vertices off their edges. A left-handed frame (a mirrored body's) has no STEP form: its surface is
//! written right-handed and the face's sense turned, which is the same face. A B-spline
//! curve or surface is written with its knots run into values and multiplicities, rational
//! ones as the complex entity with their weights; a swept surface names its generator. A
//! sheet body has no solid to write and is refused.
//!
//! `writeReported` returns the text with a `Report`: what was written (solids, shells,
//! faces, edges, vertices, the degenerate edges STEP has no entity for, the free-form
//! curves and surfaces written as B-splines, entities, bytes) and an **exchange error
//! bound**, what a reader may find the geometry off by: the largest gap recorded on a
//! vertex or edge, plus the frames' departure from orthonormal, plus 64 ulp of the largest
//! coordinate (research/opengeometry.md §2). The counts and the bound go into the file's
//! `FILE_DESCRIPTION` too, so a reader can compare them with what it finds.

const std = @import("std");
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const nurbs = @import("../geometry/nurbs.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const Body = body_mod.Body;
const Vec3 = vec.Vec3;

pub const Error = error{
    OutOfMemory,
    /// No body, or a sheet body: STEP's solid form has no open shells.
    NotSolid,
    /// A NURBS, extrusion or revolution: M1 writes them.
    NotImplemented,
    /// A traversal did not close.
    Corrupt,
    /// A body of several outer shells and voids: which shell holds each void is a query
    /// (`decompose`), not the writer's; write the body's parts.
    VoidsInParts,
};

/// The entity ids of the header; bodies start after them.
pub const HEADER_ENTITIES: u32 = 16;
/// The longest a REAL is written in decimals (`Real`): a coordinate's seventeen
/// significant digits with the zeros to a point between 1e-30 and 1e30; past that, with
/// an exponent (at most 24 characters).
const REAL_DIGITS = 64;
/// The rounding share of a coordinate the error bound allows a reader: 64 ulp.
const READER_ULPS: f64 = 64.0 * std.math.floatEps(f64);

/// The names of the entities the writer writes a body's topology with, and the point and
/// representation they hang from: what the audit of its text (io/step_audit_test.zig)
/// reads back.
pub const Entity = struct {
    pub const point = "CARTESIAN_POINT";
    pub const vertex = "VERTEX_POINT";
    pub const edge = "EDGE_CURVE";
    pub const oriented_edge = "ORIENTED_EDGE";
    pub const loop = "EDGE_LOOP";
    pub const outer_bound = "FACE_OUTER_BOUND";
    pub const bound = "FACE_BOUND";
    pub const face = "ADVANCED_FACE";
    pub const shell = "CLOSED_SHELL";
    /// A void's shell, under orientation `.F.`
    pub const oriented_shell = "ORIENTED_CLOSED_SHELL";
    pub const solid = "MANIFOLD_SOLID_BREP";
    pub const solid_with_voids = "BREP_WITH_VOIDS";
    /// The header's representation, which lists the solids
    pub const representation = "ADVANCED_BREP_SHAPE_REPRESENTATION";
};

/// What a STEP file holds and how far its geometry may be off (the module doc).
pub const Report = struct {
    solids: u32 = 0,
    shells: u32 = 0,
    faces: u32 = 0,
    edges: u32 = 0,
    vertices: u32 = 0,
    /// Poles and apices: points, which STEP's loops close over; not written.
    degenerate_edges: u32 = 0,
    bspline_curves: u32 = 0,
    bspline_surfaces: u32 = 0,
    entities: u32 = 0,
    bytes: u64 = 0,
    /// The largest gap, plus the frames' departure from orthonormal, plus 64 ulp of the
    /// largest coordinate, over every body.
    error_bound: f64 = 0,
};

/// A written file with its report.
pub const Written = struct { text: []u8, report: Report };

const Writer = struct {
    allocator: std.mem.Allocator,
    out: std.Io.Writer.Allocating,
    next: u32 = HEADER_ENTITIES,
    report: Report = .{},

    fn init(allocator: std.mem.Allocator) Writer {
        return .{ .allocator = allocator, .out = .init(allocator) };
    }

    /// Writes `#id=<fmt>;` and returns the id.
    fn emit(self: *Writer, comptime fmt: []const u8, args: anytype) Error!u32 {
        self.next += 1;
        self.out.writer.print("#{d}=" ++ fmt ++ ";\n", .{self.next} ++ args) catch return error.OutOfMemory;
        return self.next;
    }

    fn point(self: *Writer, p: Vec3) Error!u32 {
        return self.emit(Entity.point ++ "('',({f},{f},{f}))", .{ real(p[0]), real(p[1]), real(p[2]) });
    }

    fn direction(self: *Writer, d: Vec3) Error!u32 {
        return self.emit("DIRECTION('',({f},{f},{f}))", .{ real(d[0]), real(d[1]), real(d[2]) });
    }

    /// `AXIS2_PLACEMENT_3D` at `origin` with axis `z` and reference direction `x`.
    fn placement(self: *Writer, origin: Vec3, z: Vec3, x: Vec3) Error!u32 {
        const o = try self.point(origin);
        const az = try self.direction(z);
        const ax = try self.direction(x);
        return self.emit("AXIS2_PLACEMENT_3D('',#{d},#{d},#{d})", .{ o, az, ax });
    }
};

/// A number as STEP wants it: the shortest text that reads back exactly, with a decimal
/// point (a REAL literal must have one). In decimals where they fit `REAL_DIGITS`; else
/// with an exponent, as ISO 10303-21 writes one: a point in the mantissa, a capital E
/// (`5.E-324`). A coordinate of 1e-300 is three hundred digits as decimals, and the writer
/// panicked on it (the solids fuzzer through the STEP corpus, 2026-11-14: a solid moved by
/// the least float).
const Real = struct {
    value: f64,
    pub fn format(self: Real, w: *std.Io.Writer) std.Io.Writer.Error!void {
        var buf: [REAL_DIGITS]u8 = undefined;
        if (std.fmt.bufPrint(&buf, "{d}", .{self.value})) |text| {
            try w.writeAll(text);
            if (std.mem.indexOfScalar(u8, text, '.') == null) try w.writeAll(".");
            return;
        } else |_| {}
        const text = std.fmt.bufPrint(&buf, "{e}", .{self.value}) catch unreachable;
        const e = std.mem.indexOfScalar(u8, text, 'e').?;
        try w.writeAll(text[0..e]);
        if (std.mem.indexOfScalar(u8, text[0..e], '.') == null) try w.writeAll(".");
        try w.print("E{s}", .{text[e + 1 ..]});
    }
};

fn real(v: f64) Real {
    return .{ .value = v };
}

/// The STEP file of `bodies`, each a solid, the caller's to free.
pub fn write(allocator: std.mem.Allocator, bodies: []const *const Body) Error![]u8 {
    const written = try writeReported(allocator, bodies);
    return written.text;
}

/// The STEP file of `bodies`, each a solid, with its report; the text is the caller's to
/// free. The bodies' entities are written first and the header, which describes them,
/// composed after (an entity's id does not depend on its place in the file).
pub fn writeReported(allocator: std.mem.Allocator, bodies: []const *const Body) Error!Written {
    if (bodies.len == 0) return error.NotSolid;
    for (bodies) |b| if (b.kind != .solid or b.isEmpty()) return error.NotSolid;
    for (bodies) |b| if (!writesWhole(b)) return error.VoidsInParts;
    var w = Writer.init(allocator);
    defer w.out.deinit();
    // Every solid's id comes first, so the representation can list them: one per outer
    // shell of each body
    var n_solids: u32 = 0;
    for (bodies) |b| n_solids += @intCast(outerShells(b));
    const first_solid = w.next + 1;
    w.next += n_solids;
    var solid_id = first_solid;
    for (bodies) |b| {
        try writeBody(&w, b, solid_id);
        solid_id += @intCast(outerShells(b));
        w.report.error_bound = @max(w.report.error_bound, exchangeErrorBound(b));
    }
    w.report.entities = w.next;
    const r = &w.report;
    var xsect: f64 = 0;
    for (bodies) |b| xsect = @max(xsect, b.tol.xsect);
    var file: std.Io.Writer.Allocating = .init(allocator);
    errdefer file.deinit();
    file.writer.print(
        \\ISO-10303-21;
        \\HEADER;
        \\FILE_DESCRIPTION(('KupCAD B-Rep export','{d} solids, {d} shells, {d} faces, {d} edges, {d} vertices, error bound {e}'),'2;1');
        \\FILE_NAME('kupcad_export.step','',(''),(''),'','','');
        \\FILE_SCHEMA(('AUTOMOTIVE_DESIGN {{ 1 0 10303 214 1 1 1 1 }}'));
        \\ENDSEC;
        \\DATA;
        \\#1=APPLICATION_PROTOCOL_DEFINITION('international standard','automotive_design',2001,#2);
        \\#2=APPLICATION_CONTEXT('core data for automotive mechanical design processes');
        \\#3=SHAPE_DEFINITION_REPRESENTATION(#4,#10);
        \\#4=PRODUCT_DEFINITION_SHAPE('','',#5);
        \\#5=PRODUCT_DEFINITION('design','',#6,#9);
        \\#6=PRODUCT_DEFINITION_FORMATION('','',#7);
        \\#7=PRODUCT('KupCAD Part','KupCAD Part','',(#8));
        \\#8=PRODUCT_CONTEXT('',#2,'mechanical');
        \\#9=PRODUCT_DEFINITION_CONTEXT('part definition',#2,'design');
        \\
    ++ "#10=" ++ Entity.representation ++ "('',(", .{ r.solids, r.shells, r.faces, r.edges, r.vertices, r.error_bound }) catch return error.OutOfMemory;
    for (0..n_solids) |i| {
        file.writer.print("{s}#{d}", .{ if (i > 0) "," else "", first_solid + @as(u32, @intCast(i)) }) catch return error.OutOfMemory;
    }
    file.writer.print(
        \\),#12);
        \\#12=(GEOMETRIC_REPRESENTATION_CONTEXT(3) GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT((#13)) GLOBAL_UNIT_ASSIGNED_CONTEXT((#14,#15,#16)) REPRESENTATION_CONTEXT('Context #1','3D Context with UNITS and UNCERTAINTY'));
        \\#13=UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE({f}),#14,'distance_accuracy_value','confusion accuracy');
        \\#14=(LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.MILLI.,.METRE.));
        \\#15=(NAMED_UNIT(*) PLANE_ANGLE_UNIT() SI_UNIT($,.RADIAN.));
        \\#16=(NAMED_UNIT(*) SI_UNIT($,.STERADIAN.) SOLID_ANGLE_UNIT());
        \\
    , .{real(xsect + r.error_bound)}) catch return error.OutOfMemory;
    file.writer.writeAll(w.out.written()) catch return error.OutOfMemory;
    file.writer.writeAll("ENDSEC;\nEND-ISO-10303-21;\n") catch return error.OutOfMemory;
    const text = file.toOwnedSlice() catch return error.OutOfMemory;
    w.report.bytes = text.len;
    return .{ .text = text, .report = w.report };
}

/// How far a reader may find the body's geometry off: the largest gap of a vertex or
/// edge, plus the largest departure of a surface's or circle's frame from orthonormal
/// (a reader rebuilds the frame from the directions as written), plus 64 ulp of the
/// largest coordinate (what it may round them by).
fn exchangeErrorBound(body: *const Body) f64 {
    var gap: f64 = 0;
    var magnitude: f64 = 0;
    for (body.vertices.items) |v| {
        if (v.tombstone) continue;
        gap = @max(gap, v.gap);
        for (body.geometry.point(v.point)) |x| magnitude = @max(magnitude, @abs(x));
    }
    for (body.edges.items) |e| {
        if (!e.flags.tombstone) gap = @max(gap, e.gap);
    }
    var skew: f64 = 0;
    const g = &body.geometry;
    for (g.planes.items) |s| skew = @max(skew, s.frame.skew());
    for (g.cylinders.items) |s| skew = @max(skew, s.frame.skew());
    for (g.cones.items) |s| skew = @max(skew, s.frame.skew());
    for (g.spheres.items) |s| skew = @max(skew, s.frame.skew());
    for (g.tori.items) |s| skew = @max(skew, s.frame.skew());
    for (g.revolutions.items) |s| skew = @max(skew, s.frame.skew());
    for (g.circles.items) |c| skew = @max(skew, geometry.axesSkew(c.x, c.y));
    for (g.ellipses.items) |e| skew = @max(skew, geometry.axesSkew(e.x, e.y));
    return gap + skew + READER_ULPS * magnitude;
}

/// The outer shells of a body, each written as a solid.
fn outerShells(body: *const Body) usize {
    var n: usize = 0;
    for (body.shells.items) |s| n += @intFromBool(!s.tombstone and s.kind == .outer);
    return n;
}

/// Whether the writer takes `body` as it is: not several outer shells with voids, whose
/// parts (`decompose`) it takes instead.
pub fn writesWhole(body: *const Body) bool {
    return voidShells(body) == 0 or outerShells(body) <= 1;
}

fn voidShells(body: *const Body) usize {
    var n: usize = 0;
    for (body.shells.items) |s| n += @intFromBool(!s.tombstone and s.kind == .void);
    return n;
}

/// Writes the body's shells; its outer ones as the solids `first_solid_id` onward.
fn writeBody(w: *Writer, body: *const Body, first_solid_id: u32) Error!void {
    const allocator = w.allocator;
    // Vertices once
    const vertex_ids = try allocator.alloc(u32, body.vertices.items.len);
    defer allocator.free(vertex_ids);
    for (body.vertices.items, 0..) |v, i| {
        if (v.tombstone) continue;
        const p = try w.point(body.geometry.point(v.point));
        vertex_ids[i] = try w.emit(Entity.vertex ++ "('',#{d})", .{p});
        w.report.vertices += 1;
    }
    // Edges once, each with its curve
    const edge_ids = try allocator.alloc(u32, body.edges.items.len);
    defer allocator.free(edge_ids);
    for (body.edges.items, 0..) |e, i| {
        // A degenerate edge (a pole, an apex) is a point: STEP has no entity for it and
        // readers close the loop over it (what OCCT writes)
        if (e.flags.tombstone) continue;
        if (e.flags.degenerate) {
            w.report.degenerate_edges += 1;
            continue;
        }
        const curve_id = try writeCurve(w, body.geometry.curve(e.curve));
        edge_ids[i] = try w.emit(Entity.edge ++ "('',#{d},#{d},#{d},.T.)", .{ vertex_ids[@backingInt(e.start)], vertex_ids[@backingInt(e.end)], curve_id });
        w.report.edges += 1;
    }
    // Faces: their loops of oriented edges, their surface, their bounds
    var face_ids = std.ArrayList(u32).empty;
    defer face_ids.deinit(allocator);
    const shell_ids = try allocator.alloc(u32, body.shells.items.len);
    defer allocator.free(shell_ids);
    var shells = traverse.Shells.init(body);
    while (try shells.next()) |s| {
        face_ids.clearRetainingCapacity();
        // A void is written as the cavity's own boundary: every face turned
        const reversed = body.shell(s).kind == .void;
        var faces = traverse.Faces.init(body, s);
        while (try faces.next()) |f| {
            const face = body.face(f);
            var bound_ids = std.ArrayList(u32).empty;
            defer bound_ids.deinit(allocator);
            var loops = traverse.Loops.init(body, f);
            var first = true;
            while (try loops.next()) |l| {
                var oriented = std.ArrayList(u32).empty;
                defer oriented.deinit(allocator);
                var coedges = traverse.Coedges.init(body, l);
                while (try coedges.next()) |c| {
                    const ce = body.coedge(c);
                    if (body.edge(ce.edge).flags.degenerate) continue;
                    try oriented.append(allocator, try w.emit(Entity.oriented_edge ++ "('',*,*,#{d},.{s}.)", .{ edge_ids[@backingInt(ce.edge)], if (ce.same_sense) "T" else "F" }));
                }
                w.next += 1;
                const loop_id = w.next;
                w.out.writer.print("#{d}=" ++ Entity.loop ++ "('',(", .{loop_id}) catch return error.OutOfMemory;
                for (oriented.items, 0..) |id, k| w.out.writer.print("{s}#{d}", .{ if (k > 0) "," else "", id }) catch return error.OutOfMemory;
                w.out.writer.writeAll("));\n") catch return error.OutOfMemory;
                try bound_ids.append(allocator, try w.emit("{s}('',#{d},.{s}.)", .{ if (first) Entity.outer_bound else Entity.bound, loop_id, if (reversed) "F" else "T" }));
                first = false;
            }
            const surface = body.geometry.surface(face.surface);
            const written = try writeSurface(w, surface);
            // A left-handed frame is written right-handed: its normal turns, so the sense does
            const sense = (face.same_sense != written.flipped) != reversed;
            w.next += 1;
            const face_id = w.next;
            w.out.writer.print("#{d}=" ++ Entity.face ++ "('',(", .{face_id}) catch return error.OutOfMemory;
            for (bound_ids.items, 0..) |id, k| w.out.writer.print("{s}#{d}", .{ if (k > 0) "," else "", id }) catch return error.OutOfMemory;
            w.out.writer.print("),#{d},.{s}.);\n", .{ written.id, if (sense) "T" else "F" }) catch return error.OutOfMemory;
            try face_ids.append(allocator, face_id);
            w.report.faces += 1;
        }
        w.next += 1;
        const shell_id = w.next;
        w.out.writer.print("#{d}=" ++ Entity.shell ++ "('',(", .{shell_id}) catch return error.OutOfMemory;
        for (face_ids.items, 0..) |id, k| w.out.writer.print("{s}#{d}", .{ if (k > 0) "," else "", id }) catch return error.OutOfMemory;
        w.out.writer.writeAll("));\n") catch return error.OutOfMemory;
        w.report.shells += 1;
        shell_ids[@backingInt(s)] = shell_id;
    }
    // The solids, in the order of the shells' table. A body with voids has one outer shell
    // (`writeReported` refuses one of several), and it holds them all.
    var void_ids = std.ArrayList(u32).empty;
    defer void_ids.deinit(allocator);
    for (body.shells.items, shell_ids) |shell, id| {
        if (shell.tombstone or shell.kind != .void) continue;
        try void_ids.append(allocator, try w.emit(Entity.oriented_shell ++ "('',*,#{d},.F.)", .{id}));
    }
    var solid_id = first_solid_id;
    for (body.shells.items, shell_ids) |shell, shell_id| {
        if (shell.tombstone or shell.kind != .outer) continue;
        if (void_ids.items.len == 0) {
            w.out.writer.print("#{d}=" ++ Entity.solid ++ "('',#{d});\n", .{ solid_id, shell_id }) catch return error.OutOfMemory;
        } else {
            w.out.writer.print("#{d}=" ++ Entity.solid_with_voids ++ "('',#{d},(", .{ solid_id, shell_id }) catch return error.OutOfMemory;
            for (void_ids.items, 0..) |id, i| w.out.writer.print("{s}#{d}", .{ if (i > 0) "," else "", id }) catch return error.OutOfMemory;
            w.out.writer.writeAll("));\n") catch return error.OutOfMemory;
        }
        solid_id += 1;
        w.report.solids += 1;
    }
    if (solid_id == first_solid_id) return error.NotSolid;
}

fn writeCurve(w: *Writer, c: curves.Curve) Error!u32 {
    switch (c) {
        .line => |l| {
            const o = try w.point(l.o);
            const d = try w.direction(l.d);
            const v = try w.emit("VECTOR('',#{d},1.)", .{d});
            return w.emit("LINE('',#{d},#{d})", .{ o, v });
        },
        .circle => |ci| {
            const p = try w.placement(ci.c, ci.normal(), ci.x);
            return w.emit("CIRCLE('',#{d},{f})", .{ p, real(ci.r) });
        },
        .ellipse => |e| {
            const p = try w.placement(e.c, e.normal(), e.x);
            return w.emit("ELLIPSE('',#{d},{f},{f})", .{ p, real(e.a), real(e.b) });
        },
        .nurbs => |n| {
            w.report.bspline_curves += 1;
            return writeBSplineCurve(w, n);
        },
    }
}

/// `B_SPLINE_CURVE_WITH_KNOTS`, or the rational complex entity when a weight is not 1:
/// the control points as Cartesian points, the knots run into distinct values with their
/// multiplicities (Part 42 wants the end multiplicities `p + 1`, which the records keep).
fn writeBSplineCurve(w: *Writer, n: nurbs.Curve) Error!u32 {
    const allocator = w.allocator;
    const point_ids = try allocator.alloc(u32, n.points.len);
    defer allocator.free(point_ids);
    for (n.points, point_ids) |q, *id| id.* = try w.point(vec.project4(q));
    var runs = try knotRuns(allocator, n.knots);
    defer runs.deinit(allocator);
    w.next += 1;
    const id = w.next;
    const out = &w.out.writer;
    if (isRational(n.points)) {
        out.print("#{d}=(BOUNDED_CURVE() B_SPLINE_CURVE({d},", .{ id, n.degree }) catch return error.OutOfMemory;
        try writeIds(out, point_ids);
        out.writeAll(",.UNSPECIFIED.,.F.,.F.) B_SPLINE_CURVE_WITH_KNOTS(") catch return error.OutOfMemory;
        try runs.write(out);
        out.writeAll(",.UNSPECIFIED.) CURVE() GEOMETRIC_REPRESENTATION_ITEM() RATIONAL_B_SPLINE_CURVE(") catch return error.OutOfMemory;
        try writeWeights(out, n.points);
        out.writeAll(") REPRESENTATION_ITEM(''));\n") catch return error.OutOfMemory;
    } else {
        out.print("#{d}=B_SPLINE_CURVE_WITH_KNOTS('',{d},", .{ id, n.degree }) catch return error.OutOfMemory;
        try writeIds(out, point_ids);
        out.writeAll(",.UNSPECIFIED.,.F.,.F.,") catch return error.OutOfMemory;
        try runs.write(out);
        out.writeAll(",.UNSPECIFIED.);\n") catch return error.OutOfMemory;
    }
    return id;
}

/// `B_SPLINE_SURFACE_WITH_KNOTS`, or the rational complex entity: the control points as a
/// list of lists, the outer along u (a row per `i`, varying `j`), as the records store
/// them with `u` fastest.
fn writeBSplineSurface(w: *Writer, n: nurbs.Surface) Error!u32 {
    const allocator = w.allocator;
    const point_ids = try allocator.alloc(u32, n.points.len);
    defer allocator.free(point_ids);
    for (n.points, point_ids) |q, *id| id.* = try w.point(vec.project4(q));
    var runs_u = try knotRuns(allocator, n.knots_u);
    defer runs_u.deinit(allocator);
    var runs_v = try knotRuns(allocator, n.knots_v);
    defer runs_v.deinit(allocator);
    w.next += 1;
    const id = w.next;
    const out = &w.out.writer;
    const rational = isRational(n.points);
    if (rational) {
        out.print("#{d}=(BOUNDED_SURFACE() B_SPLINE_SURFACE({d},{d},", .{ id, n.degree_u, n.degree_v }) catch return error.OutOfMemory;
    } else {
        out.print("#{d}=B_SPLINE_SURFACE_WITH_KNOTS('',{d},{d},", .{ id, n.degree_u, n.degree_v }) catch return error.OutOfMemory;
    }
    out.writeAll("(") catch return error.OutOfMemory;
    for (0..n.count_u) |i| {
        if (i > 0) out.writeAll(",") catch return error.OutOfMemory;
        out.writeAll("(") catch return error.OutOfMemory;
        for (0..n.count_v) |j| out.print("{s}#{d}", .{ if (j > 0) "," else "", point_ids[i + j * n.count_u] }) catch return error.OutOfMemory;
        out.writeAll(")") catch return error.OutOfMemory;
    }
    out.writeAll(")") catch return error.OutOfMemory;
    if (rational) {
        out.writeAll(",.UNSPECIFIED.,.F.,.F.,.F.) B_SPLINE_SURFACE_WITH_KNOTS(") catch return error.OutOfMemory;
        try runs_u.writeMultiplicities(out);
        out.writeAll(",") catch return error.OutOfMemory;
        try runs_v.writeMultiplicities(out);
        out.writeAll(",") catch return error.OutOfMemory;
        try runs_u.writeKnots(out);
        out.writeAll(",") catch return error.OutOfMemory;
        try runs_v.writeKnots(out);
        out.writeAll(",.UNSPECIFIED.) GEOMETRIC_REPRESENTATION_ITEM() RATIONAL_B_SPLINE_SURFACE((") catch return error.OutOfMemory;
        for (0..n.count_u) |i| {
            if (i > 0) out.writeAll(",") catch return error.OutOfMemory;
            out.writeAll("(") catch return error.OutOfMemory;
            for (0..n.count_v) |j| out.print("{s}{f}", .{ if (j > 0) "," else "", real(n.points[i + j * n.count_u][3]) }) catch return error.OutOfMemory;
            out.writeAll(")") catch return error.OutOfMemory;
        }
        out.writeAll(")) REPRESENTATION_ITEM('') SURFACE());\n") catch return error.OutOfMemory;
    } else {
        out.writeAll(",.UNSPECIFIED.,.F.,.F.,.F.,") catch return error.OutOfMemory;
        try runs_u.writeMultiplicities(out);
        out.writeAll(",") catch return error.OutOfMemory;
        try runs_v.writeMultiplicities(out);
        out.writeAll(",") catch return error.OutOfMemory;
        try runs_u.writeKnots(out);
        out.writeAll(",") catch return error.OutOfMemory;
        try runs_v.writeKnots(out);
        out.writeAll(",.UNSPECIFIED.);\n") catch return error.OutOfMemory;
    }
    return id;
}

/// Whether any control point's weight is not 1: then the curve or surface is written as
/// the rational complex entity, with the weights.
fn isRational(points: []const vec.Vec4) bool {
    for (points) |q| if (q[3] != 1.0) return true;
    return false;
}

fn writeIds(out: *std.Io.Writer, ids: []const u32) Error!void {
    out.writeAll("(") catch return error.OutOfMemory;
    for (ids, 0..) |id, k| out.print("{s}#{d}", .{ if (k > 0) "," else "", id }) catch return error.OutOfMemory;
    out.writeAll(")") catch return error.OutOfMemory;
}

fn writeWeights(out: *std.Io.Writer, points: []const vec.Vec4) Error!void {
    out.writeAll("(") catch return error.OutOfMemory;
    for (points, 0..) |q, k| out.print("{s}{f}", .{ if (k > 0) "," else "", real(q[3]) }) catch return error.OutOfMemory;
    out.writeAll(")") catch return error.OutOfMemory;
}

/// A knot vector run into its distinct values and their multiplicities, as Part 42
/// writes it.
const KnotRuns = struct {
    knots: std.ArrayList(f64) = .empty,
    multiplicities: std.ArrayList(u32) = .empty,

    fn deinit(self: *KnotRuns, allocator: std.mem.Allocator) void {
        self.knots.deinit(allocator);
        self.multiplicities.deinit(allocator);
    }

    /// `(multiplicities),(knots)`.
    fn write(self: *const KnotRuns, out: *std.Io.Writer) Error!void {
        try self.writeMultiplicities(out);
        out.writeAll(",") catch return error.OutOfMemory;
        try self.writeKnots(out);
    }

    fn writeMultiplicities(self: *const KnotRuns, out: *std.Io.Writer) Error!void {
        out.writeAll("(") catch return error.OutOfMemory;
        for (self.multiplicities.items, 0..) |m, k| out.print("{s}{d}", .{ if (k > 0) "," else "", m }) catch return error.OutOfMemory;
        out.writeAll(")") catch return error.OutOfMemory;
    }

    fn writeKnots(self: *const KnotRuns, out: *std.Io.Writer) Error!void {
        out.writeAll("(") catch return error.OutOfMemory;
        for (self.knots.items, 0..) |u, k| out.print("{s}{f}", .{ if (k > 0) "," else "", real(u) }) catch return error.OutOfMemory;
        out.writeAll(")") catch return error.OutOfMemory;
    }
};

fn knotRuns(allocator: std.mem.Allocator, knots: []const f64) Error!KnotRuns {
    var runs = KnotRuns{};
    errdefer runs.deinit(allocator);
    for (knots) |u| {
        if (runs.knots.items.len > 0 and runs.knots.items[runs.knots.items.len - 1] == u) {
            runs.multiplicities.items[runs.multiplicities.items.len - 1] += 1;
        } else {
            try runs.knots.append(allocator, u);
            try runs.multiplicities.append(allocator, 1);
        }
    }
    return runs;
}

const WrittenSurface = struct { id: u32, flipped: bool };

fn writeSurface(w: *Writer, s: surfaces.Surface) Error!WrittenSurface {
    switch (s) {
        .plane => |p| {
            const pl = try w.placement(p.frame.origin, p.frame.z, p.frame.x);
            return .{ .id = try w.emit("PLANE('',#{d})", .{pl}), .flipped = p.frame.sign() < 0 };
        },
        .cylinder => |c| {
            const pl = try w.placement(c.frame.origin, c.frame.z, c.frame.x);
            return .{ .id = try w.emit("CYLINDRICAL_SURFACE('',#{d},{f})", .{ pl, real(c.r) }), .flipped = c.frame.sign() < 0 };
        },
        .cone => |c| {
            // STEP's semi-angle is positive (OpenCascade reads a negative one as zero): a
            // cone narrowing along its axis is the same surface widening along the axis
            // reversed, the same radius where the frames' origins coincide; the placement's
            // y follows its axis and x, so the handedness, and `flipped`, stay the frame's
            const axis = if (c.half_angle < 0) vec.neg(c.frame.z) else c.frame.z;
            const pl = try w.placement(c.frame.origin, axis, c.frame.x);
            return .{ .id = try w.emit("CONICAL_SURFACE('',#{d},{f},{f})", .{ pl, real(c.r), real(@abs(c.half_angle)) }), .flipped = c.frame.sign() < 0 };
        },
        .sphere => |sp| {
            const pl = try w.placement(sp.frame.origin, sp.frame.z, sp.frame.x);
            return .{ .id = try w.emit("SPHERICAL_SURFACE('',#{d},{f})", .{ pl, real(sp.r) }), .flipped = sp.frame.sign() < 0 };
        },
        .torus => |t| {
            // STEP's radii are positive (ISO 10303-42), and a tube reaching past the axis is a
            // `degenerate_toroidal_surface`, of whose two sheets a face is on the outer, an
            // apple, or the inner, a lemon: ours of a negative major radius, half a turn round.
            // The normal of either sheet points out of what it encloses, as ours (4.5.64, NOTE
            // 1: the inner one's against its parametrization), so the sense is the frame's.
            // OpenCascade takes the parametrization's; its shape healing turns most lemons
            // right again, but one of a disc centred half its radius past the axis it reads
            // inside out in most places, as it read the negative radius
            const pl = try w.placement(t.frame.origin, t.frame.z, t.frame.x);
            const major = @abs(t.major);
            const id = if (major < t.minor)
                try w.emit("DEGENERATE_TOROIDAL_SURFACE('',#{d},{f},{f},{s})", .{ pl, real(major), real(t.minor), if (t.major > 0) ".T." else ".F." })
            else
                try w.emit("TOROIDAL_SURFACE('',#{d},{f},{f})", .{ pl, real(major), real(t.minor) });
            return .{ .id = id, .flipped = t.frame.sign() < 0 };
        },
        .extrusion => |e| {
            // The generator curve swept along a unit vector
            const curve_id = try writeCurve(w, e.curve);
            const d = try w.direction(e.d);
            const v = try w.emit("VECTOR('',#{d},1.)", .{d});
            return .{ .id = try w.emit("SURFACE_OF_LINEAR_EXTRUSION('',#{d},#{d})", .{ curve_id, v }), .flipped = false };
        },
        .revolution => |r| {
            const curve_id = try writeCurve(w, r.curve);
            const o = try w.point(r.frame.origin);
            const z = try w.direction(r.frame.z);
            const axis = try w.emit("AXIS1_PLACEMENT('',#{d},#{d})", .{ o, z });
            // STEP turns the generator right-handed about the axis written; Locus turns it
            // through the frame's `x` and `y` (`Revolution.turn`), so its normal follows the
            // frame's handedness, and a mirrored frame's is STEP's reversed
            return .{ .id = try w.emit("SURFACE_OF_REVOLUTION('',#{d},#{d})", .{ curve_id, axis }), .flipped = r.frame.sign() < 0 };
        },
        .nurbs => |n| {
            w.report.bspline_surfaces += 1;
            return .{ .id = try writeBSplineSurface(w, n), .flipped = false };
        },
    }
}
