//! Some of a body's shells as a body of their own: their faces, loops, coedges, edges and
//! vertices, the geometry and the tags those use, each table in the order it had (what taking
//! the other shells away and compacting leaves). In the time and room of what the shells
//! hold, so a body of many parts is taken apart in the time of the whole: each part a copy of
//! the whole body, cut down, was 25 s and as many copies of its geometry for 6,400 boxes (the
//! code audit, 2026-12-31).

const std = @import("std");
const types = @import("types.zig");
const body_mod = @import("body.zig");
const traverse = @import("traverse.zig");
const geometry_extract = @import("../geometry/extract.zig");
const Numbering = @import("../math/numbering.zig").Numbering;
const Body = body_mod.Body;
const Tag = types.Tag;

pub const Error = body_mod.Error || traverse.Error;

pub const Extractor = struct {
    allocator: std.mem.Allocator,
    from: *const Body,
    vertices: Numbering,
    edges: Numbering,
    coedges: Numbering,
    loops: Numbering,
    faces: Numbering,
    /// The rows of the tag table, tag `t`'s at `t - 1`.
    rows: Numbering,
    geometry: geometry_extract.Extractor,

    pub fn init(allocator: std.mem.Allocator, from: *const Body) error{OutOfMemory}!Extractor {
        var vertices = try Numbering.init(allocator, from.vertices.items.len);
        errdefer vertices.deinit(allocator);
        var edges = try Numbering.init(allocator, from.edges.items.len);
        errdefer edges.deinit(allocator);
        var coedges = try Numbering.init(allocator, from.coedges.items.len);
        errdefer coedges.deinit(allocator);
        var loops = try Numbering.init(allocator, from.loops.items.len);
        errdefer loops.deinit(allocator);
        var faces = try Numbering.init(allocator, from.faces.items.len);
        errdefer faces.deinit(allocator);
        var rows = try Numbering.init(allocator, from.tags.rows.items.len);
        errdefer rows.deinit(allocator);
        return .{ .allocator = allocator, .from = from, .vertices = vertices, .edges = edges, .coedges = coedges, .loops = loops, .faces = faces, .rows = rows, .geometry = try .init(allocator, &from.geometry) };
    }

    pub fn deinit(self: *Extractor) void {
        self.vertices.deinit(self.allocator);
        self.edges.deinit(self.allocator);
        self.coedges.deinit(self.allocator);
        self.loops.deinit(self.allocator);
        self.faces.deinit(self.allocator);
        self.rows.deinit(self.allocator);
        self.geometry.deinit(self.allocator);
        self.* = undefined;
    }

    /// The body of `shells`, linked in the order given and stored in that of their table; the
    /// caller's.
    pub fn of(self: *Extractor, shells: []const types.ShellIndex) Error!Body {
        defer self.clear();
        try self.takeAll(shells);
        self.vertices.settle();
        self.edges.settle();
        self.coedges.settle();
        self.loops.settle();
        self.faces.settle();
        self.rows.settle();
        const from = self.from;
        const allocator = self.allocator;
        var out = Body.init(allocator, from.tol);
        errdefer out.deinit();
        out.kind = from.kind;
        out.geometry = try self.geometry.copy(allocator);
        try out.vertices.ensureTotalCapacityPrecise(allocator, self.vertices.taken.items.len);
        for (self.vertices.taken.items) |i| {
            var v = from.vertices.items[i];
            v.point = self.geometry.point(v.point);
            v.coedge = self.coedges.of(v.coedge);
            v.tag = self.tag(v.tag);
            out.vertices.appendAssumeCapacity(v);
        }
        try out.edges.ensureTotalCapacityPrecise(allocator, self.edges.taken.items.len);
        for (self.edges.taken.items) |i| {
            var e = from.edges.items[i];
            e.curve = self.geometry.curve(e.curve);
            e.start = self.vertices.of(e.start);
            e.end = self.vertices.of(e.end);
            e.coedge = self.coedges.of(e.coedge);
            e.tag = self.tag(e.tag);
            out.edges.appendAssumeCapacity(e);
        }
        try out.coedges.ensureTotalCapacityPrecise(allocator, self.coedges.taken.items.len);
        for (self.coedges.taken.items) |i| {
            var c = from.coedges.items[i];
            c.edge = self.edges.of(c.edge);
            c.partner = self.coedges.of(c.partner);
            c.next = self.coedges.of(c.next);
            c.prev = self.coedges.of(c.prev);
            c.loop = self.loops.of(c.loop);
            c.pcurve = self.geometry.pcurve(c.pcurve);
            out.coedges.appendAssumeCapacity(c);
        }
        try out.loops.ensureTotalCapacityPrecise(allocator, self.loops.taken.items.len);
        for (self.loops.taken.items) |i| {
            var l = from.loops.items[i];
            l.face = self.faces.of(l.face);
            l.first = self.coedges.of(l.first);
            l.vertex = self.vertices.of(l.vertex);
            l.next_in_face = self.loops.of(l.next_in_face);
            out.loops.appendAssumeCapacity(l);
        }
        try self.linkShells(shells, &out);
        try out.faces.ensureTotalCapacityPrecise(allocator, self.faces.taken.items.len);
        for (self.faces.taken.items) |i| {
            var f = from.faces.items[i];
            f.surface = self.geometry.surface(f.surface);
            f.first_loop = self.loops.of(f.first_loop);
            f.next_in_shell = self.faces.of(f.next_in_shell);
            f.tag = self.tag(f.tag);
            out.faces.appendAssumeCapacity(f);
        }
        for (0..out.shells.items.len) |s| {
            var faces = traverse.Faces.init(&out, .of(s));
            while (try faces.next()) |f| out.face(f).shell = .of(s);
        }
        // A vertex's coedge may be one of a shell left out (two shells touching there)
        for (0..out.coedges.items.len) |i| {
            const start = out.vertex(out.coedgeStart(.of(i)));
            if (start.coedge == .none) start.coedge = .of(i);
        }
        try out.tags.rows.ensureTotalCapacityPrecise(allocator, self.rows.taken.items.len);
        for (self.rows.taken.items) |i| {
            var row = from.tags.rows.items[i];
            switch (row.source) {
                .named => {},
                .split => |*parent| parent.* = self.tag(parent.*),
                .merged, .pair => |*parents| for (parents) |*parent| {
                    parent.* = self.tag(parent.*);
                },
            }
            out.tags.rows.appendAssumeCapacity(row);
        }
        return out;
    }

    /// The shells, in their table's order, each linked to the next of `shells`.
    fn linkShells(self: *Extractor, shells: []const types.ShellIndex, out: *Body) Error!void {
        const place = try self.allocator.alloc(u32, shells.len);
        defer self.allocator.free(place);
        for (place, 0..) |*p, k| p.* = @intCast(k);
        std.mem.sort(u32, place, shells, struct {
            fn before(all: []const types.ShellIndex, x: u32, y: u32) bool {
                return @backingInt(all[x]) < @backingInt(all[y]);
            }
        }.before);
        try out.shells.resize(self.allocator, shells.len);
        const stored = try self.allocator.alloc(types.ShellIndex, shells.len);
        defer self.allocator.free(stored);
        for (place, 0..) |k, s| stored[k] = .of(s);
        for (shells, 0..) |given, k| {
            var s = self.from.shell(given).*;
            s.first_face = self.faces.of(s.first_face);
            s.next_in_body = if (k + 1 < shells.len) stored[k + 1] else .none;
            out.shell(stored[k]).* = s;
        }
        if (shells.len > 0) out.first_shell = stored[0];
    }

    fn takeAll(self: *Extractor, shells: []const types.ShellIndex) Error!void {
        const from = self.from;
        for (shells) |s| {
            var faces = traverse.Faces.init(from, s);
            while (try faces.next()) |f| {
                _ = try self.faces.take(self.allocator, @backingInt(f));
                try self.geometry.takeSurface(self.allocator, from.face(f).surface);
                try self.takeTag(from.face(f).tag);
                var loops = traverse.Loops.init(from, f);
                while (try loops.next()) |l| {
                    _ = try self.loops.take(self.allocator, @backingInt(l));
                    if (from.loop(l).vertex != .none) try self.takeVertex(from.loop(l).vertex);
                    var it = traverse.Coedges.init(from, l);
                    while (try it.next()) |c| {
                        _ = try self.coedges.take(self.allocator, @backingInt(c));
                        try self.geometry.takePCurve(self.allocator, from.coedge(c).pcurve);
                        try self.takeEdge(from.coedge(c).edge);
                    }
                }
            }
        }
    }

    fn takeEdge(self: *Extractor, i: types.EdgeIndex) Error!void {
        if (!try self.edges.take(self.allocator, @backingInt(i))) return;
        const e = self.from.edge(i);
        try self.geometry.takeCurve(self.allocator, e.curve);
        try self.takeTag(e.tag);
        try self.takeVertex(e.start);
        try self.takeVertex(e.end);
    }

    fn takeVertex(self: *Extractor, i: types.VertexIndex) Error!void {
        if (!try self.vertices.take(self.allocator, @backingInt(i))) return;
        const v = self.from.vertex(i);
        try self.geometry.takePoint(self.allocator, v.point);
        try self.takeTag(v.tag);
    }

    /// Takes a tag's row and those it comes from, which are before it (`Row.parentsBefore`).
    fn takeTag(self: *Extractor, given: Tag) Error!void {
        if (given == .untagged) return;
        var next = self.rows.taken.items.len;
        _ = try self.rows.take(self.allocator, @backingInt(given) - 1);
        while (next < self.rows.taken.items.len) : (next += 1) {
            const parents: [2]Tag = switch (self.from.tags.rows.items[self.rows.taken.items[next]].source) {
                .named => continue,
                .split => |parent| .{ parent, .untagged },
                .merged, .pair => |both| both,
            };
            for (parents) |parent| if (parent != .untagged) {
                _ = try self.rows.take(self.allocator, @backingInt(parent) - 1);
            };
        }
    }

    fn tag(self: *const Extractor, given: Tag) Tag {
        return if (given == .untagged) given else Tag.of(self.rows.map[@backingInt(given) - 1] + 1);
    }

    fn clear(self: *Extractor) void {
        self.vertices.clear();
        self.edges.clear();
        self.coedges.clear();
        self.loops.clear();
        self.faces.clear();
        self.rows.clear();
        self.geometry.clear();
    }
};
