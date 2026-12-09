//! An audit of the STEP text the writer makes (step_write.zig), read back entity by entity
//! against the bodies it was written from (research/vcad-foundations.md idea 8; closing
//! M4). The writer writes each vertex and edge once from the topology, so none of this
//! should fire; it runs on every solid the oracles pass (`boolean/oracle_test.zig`'s
//! `expectSolid`: the solids fuzzer's operands, results and cuts, the edge matrix's; not
//! the replays and moved copies, `expectReplayed`) and every solid the sketch fuzzer
//! extrudes, which `check:locus-step` (OpenCascade on the tests' files) never
//! sees. Not a STEP reader: it parses the entities the writer writes, by the writer's own
//! names (`step_write.Entity`), and holds them to the rules a closed B-rep's file keeps:
//! - every reference names an entity of the file, of the kind its place takes; every
//!   entity past the header's is referenced, a topological one (an oriented edge, a loop, a
//!   bound, a face, a shell, a solid) exactly once;
//! - each EDGE_CURVE is used by exactly two ORIENTED_EDGEs, in one CLOSED_SHELL, one each
//!   way round (a bound of orientation `.F.`, a void's, turning its loop);
//! - every VERTEX_POINT is an edge's end;
//! - every EDGE_LOOP has an edge and closes, each oriented edge ending where the next starts
//!   (a degenerate edge, a pole or an apex, is not written: a point, which the loop closes
//!   over);
//! - a void is a CLOSED_SHELL under an ORIENTED_CLOSED_SHELL of orientation `.F.`;
//! - the counts (solids, shells, faces, loops, oriented edges, edges, vertices) are the
//!   bodies'.
//! The writer refuses a sheet (STEP's solid form has no open shell), so no text here holds
//! an open shell, and a sheet's rule (an edge used once on its boundary) has nothing to
//! read. A violation is a `Violation`: its rule and a message naming the entities.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const step_write = @import("step_write.zig");
const Body = @import("../topology/body.zig").Body;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const decompose = @import("../construct/decompose.zig");
const primitives = @import("../construct/primitives.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const helpers = @import("../boolean/pipeline_test.zig");
const Entity = step_write.Entity;

/// The longest message a violation keeps.
const MESSAGE_BYTES = 256;
/// Where the entities begin and end.
const DATA_START = "DATA;\n";
const DATA_END = "ENDSEC;";
/// The entities a body's topology is written with that one other entity refers to, and no
/// more: each belongs to one place of the body.
const USED_ONCE = std.EnumSet(Kind).initMany(&.{ .oriented_edge, .loop, .outer_bound, .bound, .face, .shell, .oriented_shell, .solid, .solid_with_voids });

const tol = Tolerance.fromZone(1e-5);

/// What the audit holds the text to (the module doc).
pub const Rule = enum {
    /// Not an entity as the writer writes one, or a parameter missing.
    syntax,
    /// Two entities of one id.
    duplicate_id,
    /// A reference to an id no entity has.
    dangling_reference,
    /// A reference to an entity of a kind its place does not take.
    wrong_kind,
    /// An entity past the header's that nothing refers to, or a topological one referred
    /// to more than once.
    references,
    /// An EDGE_CURVE not used by exactly two oriented edges of one shell, one each way.
    edge_use,
    /// A VERTEX_POINT that is no edge's end.
    vertex_unused,
    /// An EDGE_LOOP with no edge, or one whose edges do not run end to start.
    loop_open,
    /// A void's ORIENTED_CLOSED_SHELL not of orientation `.F.`.
    void_orientation,
    /// A count not the bodies'.
    count,
};

/// The first rule the text breaks, with a message naming the entities.
pub const Violation = struct {
    rule: Rule,
    buffer: [MESSAGE_BYTES]u8 = undefined,
    len: usize = 0,

    pub fn message(self: *const Violation) []const u8 {
        return self.buffer[0..self.len];
    }
};

/// The text of `bodies` written (`step_write.write`), held to the rules: null when it keeps
/// them all, else the first it breaks.
pub fn audit(allocator: std.mem.Allocator, text: []const u8, bodies: []const *const Body) error{OutOfMemory}!?Violation {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    var auditor: Auditor = .{ .arena = arena.allocator(), .text = text };
    auditor.run(bodies) catch |err| switch (err) {
        error.Violated => return auditor.violation,
        error.OutOfMemory => return error.OutOfMemory,
    };
    return null;
}

/// `body` written as the driver writes it (whole, or by its parts where the writer takes
/// parts: `step_write.writesWhole`), the text audited; a violation printed and failed. A
/// sheet or an empty body, which the writer refuses, is not written.
pub fn expectAudited(body: *const Body) !void {
    if (body.kind != .solid or body.isEmpty()) return;
    var exported = try Exported.of(talloc.allocator(), body);
    defer exported.deinit();
    try expectKept(exported.text, exported.bodies.items);
}

/// `text`, the writer's of `bodies`, keeps every rule; a violation printed and failed.
pub fn expectKept(text: []const u8, bodies: []const *const Body) !void {
    if (try audit(talloc.allocator(), text, bodies)) |v| {
        std.debug.print("the STEP audit ({t}): {s}\n", .{ v.rule, v.message() });
        return error.StepAuditFailed;
    }
}

/// A body's STEP text as the driver writes it: the body whole, or its parts (`decompose`)
/// where the writer takes parts (several outer shells with voids).
pub const Exported = struct {
    allocator: std.mem.Allocator,
    text: []u8,
    parts: []Body,
    bodies: std.ArrayList(*const Body),

    pub fn of(allocator: std.mem.Allocator, body: *const Body) !Exported {
        var parts: []Body = &.{};
        errdefer {
            for (parts) |*p| p.deinit();
            allocator.free(parts);
        }
        var bodies: std.ArrayList(*const Body) = .empty;
        errdefer bodies.deinit(allocator);
        if (step_write.writesWhole(body)) {
            try bodies.append(allocator, body);
        } else {
            var diag = Diagnostics.init(allocator);
            defer diag.deinit();
            parts = try decompose.decompose(allocator, body, .{}, &diag);
            for (parts) |*p| try bodies.append(allocator, p);
        }
        const text = try step_write.write(allocator, bodies.items);
        return .{ .allocator = allocator, .text = text, .parts = parts, .bodies = bodies };
    }

    pub fn deinit(self: *Exported) void {
        self.allocator.free(self.text);
        for (self.parts) |*p| p.deinit();
        self.allocator.free(self.parts);
        self.bodies.deinit(self.allocator);
    }
};

/// The entities the audit reads, one for each of the writer's names (`step_write.Entity`),
/// and the rest.
const Kind = enum { point, vertex, edge, oriented_edge, loop, outer_bound, bound, face, shell, oriented_shell, solid, solid_with_voids, representation, other };

/// Each name's kind, from the writer's names.
const KINDS = std.StaticStringMap(Kind).initComptime(kinds: {
    const kinds = std.enums.values(Kind);
    var pairs: [kinds.len - 1]struct { []const u8, Kind } = undefined;
    for (kinds[0 .. kinds.len - 1], &pairs) |k, *pair| pair.* = .{ @field(Entity, @tagName(k)), k };
    break :kinds pairs;
});

/// A kind's name, as the writer writes it.
fn nameOf(kind: Kind) []const u8 {
    return switch (kind) {
        .other => "another entity",
        inline else => |k| @field(Entity, @tagName(k)),
    };
}

/// A parameter of an entity, as far as the audit tells them apart.
const Value = union(enum) {
    ref: u32,
    list: []const Value,
    logical: bool,
    /// A string, a number, an enumeration, an omitted or derived value, a typed parameter.
    other,
};

const Record = struct {
    /// Empty for a complex entity, whose parts the audit does not read.
    name: []const u8,
    kind: Kind,
    /// Read for the topology's entities alone.
    args: []const Value,
    /// The text after `=`, for its references.
    body: []const u8,
};

const Violated = error{ Violated, OutOfMemory };

/// What the file and the bodies are compared by.
const Counted = enum { solids, shells, faces, loops, oriented_edges, edges, vertices };
const Counts = std.EnumArray(Counted, usize);

/// The entities each count counts.
const COUNTED = std.EnumArray(Counted, []const Kind).init(.{
    .solids = &.{ .solid, .solid_with_voids },
    .shells = &.{.shell},
    .faces = &.{.face},
    .loops = &.{.loop},
    .oriented_edges = &.{.oriented_edge},
    .edges = &.{.edge},
    .vertices = &.{.vertex},
});

const Auditor = struct {
    arena: std.mem.Allocator,
    text: []const u8,
    /// By id; null where no entity has it.
    records: []?Record = &.{},
    /// How many references each id has.
    referenced: []u32 = &.{},
    violation: Violation = .{ .rule = .syntax },

    fn fail(self: *Auditor, rule: Rule, comptime fmt: []const u8, args: anytype) Violated {
        self.violation = .{ .rule = rule };
        const written = std.fmt.bufPrint(&self.violation.buffer, fmt, args) catch &self.violation.buffer;
        self.violation.len = written.len;
        return error.Violated;
    }

    fn run(self: *Auditor, bodies: []const *const Body) Violated!void {
        try self.parse();
        try self.checkReferences();
        try self.checkTopology();
        try self.checkUsed();
        try self.checkCounts(bodies);
    }

    /// The DATA section's entities by id, each parsed: `#id=NAME(parameters);`, or a
    /// complex entity `#id=(…);`.
    fn parse(self: *Auditor) Violated!void {
        const start = (std.mem.indexOf(u8, self.text, DATA_START) orelse return self.fail(.syntax, "no DATA section", .{})) + DATA_START.len;
        const end = std.mem.indexOfPos(u8, self.text, start, DATA_END) orelse return self.fail(.syntax, "the DATA section does not end", .{});
        var entries: std.ArrayList(struct { id: u32, body: []const u8 }) = .empty;
        var max_id: u32 = 0;
        var at = start;
        while (true) {
            while (at < end and std.ascii.isWhitespace(self.text[at])) at += 1;
            if (at == end) break;
            if (self.text[at] != '#') return self.fail(.syntax, "an entity at byte {d} does not start with '#'", .{at});
            const eq = std.mem.indexOfScalarPos(u8, self.text, at, '=') orelse return self.fail(.syntax, "the entity at byte {d} has no '='", .{at});
            const id = std.fmt.parseInt(u32, self.text[at + 1 .. eq], 10) catch return self.fail(.syntax, "the entity at byte {d} has no id", .{at});
            const semicolon = endOf(self.text[0..end], eq + 1) orelse return self.fail(.syntax, "entity #{d} does not end with ';'", .{id});
            try entries.append(self.arena, .{ .id = id, .body = self.text[eq + 1 .. semicolon] });
            max_id = @max(max_id, id);
            at = semicolon + 1;
        }
        self.records = try self.arena.alloc(?Record, max_id + 1);
        @memset(self.records, null);
        self.referenced = try self.arena.alloc(u32, max_id + 1);
        @memset(self.referenced, 0);
        for (entries.items) |e| {
            if (self.records[e.id] != null) return self.fail(.duplicate_id, "two entities are #{d}", .{e.id});
            self.records[e.id] = try self.record(e.id, e.body);
        }
    }

    fn record(self: *Auditor, id: u32, body: []const u8) Violated!Record {
        if (body.len > 0 and body[0] == '(') return .{ .name = "", .kind = .other, .args = &.{}, .body = body };
        const open = std.mem.indexOfScalar(u8, body, '(') orelse return self.fail(.syntax, "entity #{d} has no parameters", .{id});
        const name = body[0..open];
        const kind = KINDS.get(name) orelse .other;
        // Geometry is read for its references alone
        if (kind == .other or kind == .point) return .{ .name = name, .kind = kind, .args = &.{}, .body = body };
        var parser: Parser = .{ .text = body, .at = open, .arena = self.arena };
        const args = parser.list() catch |err| switch (err) {
            error.Syntax => return self.fail(.syntax, "entity #{d}'s parameters do not parse, at byte {d} of {s}", .{ id, parser.at, body }),
            error.OutOfMemory => return error.OutOfMemory,
        };
        if (parser.at != body.len) return self.fail(.syntax, "entity #{d} goes on past its parameters: {s}", .{ id, body });
        return .{ .name = name, .kind = kind, .args = args, .body = body };
    }

    /// Every reference names an entity; each counted.
    fn checkReferences(self: *Auditor) Violated!void {
        for (self.records, 0..) |maybe, id| {
            const r = maybe orelse continue;
            var at: usize = 0;
            var quoted = false;
            while (at < r.body.len) : (at += 1) {
                const c = r.body[at];
                if (c == '\'') quoted = !quoted;
                if (quoted or c != '#') continue;
                var to = at + 1;
                while (to < r.body.len and std.ascii.isDigit(r.body[to])) to += 1;
                const target = std.fmt.parseInt(u32, r.body[at + 1 .. to], 10) catch return self.fail(.syntax, "entity #{d} has a '#' with no id", .{id});
                if (target >= self.records.len or self.records[target] == null) return self.fail(.dangling_reference, "#{d} ({s}) refers to #{d}, which no entity is", .{ id, r.name, target });
                self.referenced[target] += 1;
                at = to - 1;
            }
        }
    }

    /// The topology from the solids down: kinds, loops closing, each edge used twice in one
    /// shell, once each way.
    fn checkTopology(self: *Auditor) Violated!void {
        // Per EDGE_CURVE: the shell it was first used in, and its uses each way
        const shell_of = try self.arena.alloc(u32, self.records.len);
        @memset(shell_of, 0);
        const forward = try self.arena.alloc(u32, self.records.len);
        @memset(forward, 0);
        const backward = try self.arena.alloc(u32, self.records.len);
        @memset(backward, 0);
        for (self.records, 0..) |maybe, i| {
            const r = maybe orelse continue;
            const id: u32 = @intCast(i);
            switch (r.kind) {
                .representation => for (try self.listArg(id, 1)) |s| {
                    _ = try self.refTo(id, s, &.{ .solid, .solid_with_voids });
                },
                .solid => _ = try self.refTo(id, try self.arg(id, 1), &.{.shell}),
                .solid_with_voids => {
                    _ = try self.refTo(id, try self.arg(id, 1), &.{.shell});
                    for (try self.listArg(id, 2)) |v| _ = try self.refTo(id, v, &.{.oriented_shell});
                },
                .oriented_shell => {
                    _ = try self.refTo(id, try self.arg(id, 2), &.{.shell});
                    if (try self.logicalArg(id, 3)) return self.fail(.void_orientation, "void #{d} ({s}) has orientation .T.: a void is its cavity's shell turned, .F.", .{ id, r.name });
                },
                .shell => for (try self.listArg(id, 1)) |f| {
                    try self.useFace(id, try self.refTo(id, f, &.{.face}), shell_of, forward, backward);
                },
                .vertex => _ = try self.refTo(id, try self.arg(id, 1), &.{.point}),
                // Reached from the shells, or read below (loops)
                .point, .edge, .oriented_edge, .loop, .outer_bound, .bound, .face, .other => {},
            }
        }
        for (self.records, 0..) |maybe, i| {
            const r = maybe orelse continue;
            if (r.kind != .edge) continue;
            if (forward[i] == 1 and backward[i] == 1) continue;
            if (forward[i] + backward[i] == 0) continue; // used by no shell: `checkUsed` says so
            return self.fail(.edge_use, "#{d} ({s}) is used {d} times forward and {d} backward in {s} #{d}: a closed shell's edge is used once each way", .{ i, r.name, forward[i], backward[i], Entity.shell, shell_of[i] });
        }
        // The loops last: an edge used the wrong way breaks its loop too, and is said as such
        for (self.records, 0..) |maybe, i| {
            const r = maybe orelse continue;
            if (r.kind == .loop) try self.checkLoop(@intCast(i));
        }
    }

    /// The face's edges' uses in `shell`: each oriented edge's sense, turned with its
    /// loop where the bound's orientation is `.F.`.
    fn useFace(self: *Auditor, shell: u32, face: u32, shell_of: []u32, forward: []u32, backward: []u32) Violated!void {
        for (try self.listArg(face, 1)) |b| {
            const bound = try self.refTo(face, b, &.{ .outer_bound, .bound });
            const loop = try self.refTo(bound, try self.arg(bound, 1), &.{.loop});
            const bound_sense = try self.logicalArg(bound, 2);
            for (try self.listArg(loop, 1)) |o| {
                const oriented = try self.refTo(loop, o, &.{.oriented_edge});
                const edge = try self.refTo(oriented, try self.arg(oriented, 3), &.{.edge});
                if (shell_of[edge] != 0 and shell_of[edge] != shell) return self.fail(.edge_use, "#{d} ({s}) is used in {s}s #{d} and #{d}", .{ edge, Entity.edge, Entity.shell, shell_of[edge], shell });
                shell_of[edge] = shell;
                if (try self.logicalArg(oriented, 4) == bound_sense) forward[edge] += 1 else backward[edge] += 1;
            }
        }
    }

    /// The loop has an edge, and each oriented edge ends where the next starts, the last
    /// where the first starts.
    fn checkLoop(self: *Auditor, loop: u32) Violated!void {
        const edges = try self.listArg(loop, 1);
        if (edges.len == 0) return self.fail(.loop_open, "#{d} ({s}) has no edge", .{ loop, Entity.loop });
        for (edges, 0..) |o, k| {
            const next = edges[(k + 1) % edges.len];
            const a = try self.refTo(loop, o, &.{.oriented_edge});
            const b = try self.refTo(loop, next, &.{.oriented_edge});
            const end = (try self.ends(a))[1];
            const start = (try self.ends(b))[0];
            if (end != start) return self.fail(.loop_open, "#{d} ({s}) does not close: #{d} ends at #{d}, the next, #{d}, starts at #{d}", .{ loop, Entity.loop, a, end, b, start });
        }
    }

    /// The vertices an oriented edge runs from and to.
    fn ends(self: *Auditor, oriented: u32) Violated![2]u32 {
        const edge = try self.refTo(oriented, try self.arg(oriented, 3), &.{.edge});
        const from = try self.refTo(edge, try self.arg(edge, 1), &.{.vertex});
        const to = try self.refTo(edge, try self.arg(edge, 2), &.{.vertex});
        return if (try self.logicalArg(oriented, 4)) .{ from, to } else .{ to, from };
    }

    /// Every vertex an edge's end; every entity past the header's referenced, the
    /// topological ones once.
    fn checkUsed(self: *Auditor) Violated!void {
        const is_end = try self.arena.alloc(bool, self.records.len);
        @memset(is_end, false);
        for (self.records, 0..) |maybe, i| {
            const r = maybe orelse continue;
            if (r.kind != .edge) continue;
            for ([_]usize{ 1, 2 }) |k| is_end[try self.refTo(@intCast(i), try self.arg(@intCast(i), k), &.{.vertex})] = true;
        }
        for (self.records, 0..) |maybe, i| {
            const r = maybe orelse continue;
            if (r.kind == .vertex and !is_end[i]) return self.fail(.vertex_unused, "#{d} ({s}) is no edge's end", .{ i, r.name });
        }
        for (self.records, self.referenced, 0..) |maybe, n, i| {
            const r = maybe orelse continue;
            if (i <= step_write.HEADER_ENTITIES) continue;
            if (n == 0) return self.fail(.references, "#{d} ({s}) is referred to by no entity", .{ i, r.name });
            if (USED_ONCE.contains(r.kind) and n != 1) return self.fail(.references, "#{d} ({s}) is referred to {d} times, not once", .{ i, r.name, n });
        }
    }

    /// The file's counts the bodies'.
    fn checkCounts(self: *Auditor, bodies: []const *const Body) Violated!void {
        var found: Counts = .initFill(0);
        for (self.records) |maybe| {
            const r = maybe orelse continue;
            for (std.enums.values(Counted)) |c| {
                for (COUNTED.get(c)) |kind| {
                    if (r.kind == kind) found.getPtr(c).* += 1;
                }
            }
        }
        const expected = bodyCounts(bodies);
        for (std.enums.values(Counted)) |c| {
            const f = found.get(c);
            const e = expected.get(c);
            if (f != e) return self.fail(.count, "the file has {d} {s}, the bodies {d} {t}", .{ f, nameOf(COUNTED.get(c)[0]), e, c });
        }
    }

    /// Parameter `k` of entity `id`.
    fn arg(self: *Auditor, id: u32, k: usize) Violated!Value {
        const r = self.records[id].?;
        if (k >= r.args.len) return self.fail(.syntax, "#{d} ({s}) has no parameter {d}", .{ id, r.name, k });
        return r.args[k];
    }

    fn listArg(self: *Auditor, id: u32, k: usize) Violated![]const Value {
        return switch (try self.arg(id, k)) {
            .list => |l| l,
            else => self.fail(.syntax, "#{d} ({s})'s parameter {d} is not a list", .{ id, self.records[id].?.name, k }),
        };
    }

    fn logicalArg(self: *Auditor, id: u32, k: usize) Violated!bool {
        return switch (try self.arg(id, k)) {
            .logical => |b| b,
            else => self.fail(.syntax, "#{d} ({s})'s parameter {d} is not .T. or .F.", .{ id, self.records[id].?.name, k }),
        };
    }

    /// The id `value` refers to from `from`, an entity of one of `kinds`.
    fn refTo(self: *Auditor, from: u32, value: Value, comptime kinds: []const Kind) Violated!u32 {
        const to = switch (value) {
            .ref => |to| to,
            else => return self.fail(.syntax, "#{d} ({s}) has a {s} where a reference goes", .{ from, self.records[from].?.name, @tagName(value) }),
        };
        // `checkReferences` ran first: the target exists
        const target = self.records[to].?;
        inline for (kinds) |kind| {
            if (target.kind == kind) return to;
        }
        return self.fail(.wrong_kind, "#{d} ({s}) refers to #{d} ({s}) where it takes {s}", .{ from, self.records[from].?.name, to, if (target.name.len == 0) "a complex entity" else target.name, nameOf(kinds[0]) });
    }
};

/// What the writer writes of `bodies`: their solids (outer shells), shells, faces, loops,
/// coedges and edges but the degenerate ones (poles and apices, which STEP has no entity
/// for), and vertices.
fn bodyCounts(bodies: []const *const Body) Counts {
    var c: Counts = .initFill(0);
    for (bodies) |b| {
        const own = b.counts();
        c.getPtr(.shells).* += own.shells;
        c.getPtr(.faces).* += own.faces;
        c.getPtr(.loops).* += own.loops;
        c.getPtr(.vertices).* += own.vertices;
        for (b.shells.items) |s| c.getPtr(.solids).* += @intFromBool(!s.tombstone and s.kind == .outer);
        for (b.edges.items) |e| c.getPtr(.edges).* += @intFromBool(!e.flags.tombstone and !e.flags.degenerate);
        for (b.coedges.items) |ce| c.getPtr(.oriented_edges).* += @intFromBool(!ce.tombstone and !b.edge(ce.edge).flags.degenerate);
    }
    return c;
}

/// Where the entity whose text starts at `from` ends: its `;`, outside strings.
fn endOf(text: []const u8, from: usize) ?usize {
    var quoted = false;
    for (text[from..], from..) |c, i| {
        if (c == '\'') quoted = !quoted;
        if (!quoted and c == ';') return i;
    }
    return null;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// A parameter list of ISO 10303-21's grammar, as far as the writer writes it.
const Parser = struct {
    text: []const u8,
    at: usize,
    arena: std.mem.Allocator,

    const Error = error{ Syntax, OutOfMemory };

    /// `(value, …)`.
    fn list(p: *Parser) Error![]const Value {
        try p.expect('(');
        var values: std.ArrayList(Value) = .empty;
        if (p.peek() == ')') {
            p.at += 1;
            return values.items;
        }
        while (true) {
            try values.append(p.arena, try p.value());
            const c = p.peek() orelse return error.Syntax;
            p.at += 1;
            switch (c) {
                ',' => {},
                ')' => return values.items,
                else => return error.Syntax,
            }
        }
    }

    fn value(p: *Parser) Error!Value {
        const c = p.peek() orelse return error.Syntax;
        switch (c) {
            '#' => {
                const from = p.at + 1;
                p.at = from;
                while (p.at < p.text.len and std.ascii.isDigit(p.text[p.at])) p.at += 1;
                return .{ .ref = std.fmt.parseInt(u32, p.text[from..p.at], 10) catch return error.Syntax };
            },
            '(' => return .{ .list = try p.list() },
            '\'' => {
                // A quote inside a string is written twice
                p.at += 1;
                while (true) {
                    const q = std.mem.indexOfScalarPos(u8, p.text, p.at, '\'') orelse return error.Syntax;
                    p.at = q + 1;
                    if (p.peek() != '\'') return .other;
                    p.at += 1;
                }
            },
            '.' => {
                const close = std.mem.indexOfScalarPos(u8, p.text, p.at + 1, '.') orelse return error.Syntax;
                const word = p.text[p.at + 1 .. close];
                p.at = close + 1;
                if (eql(word, "T")) return .{ .logical = true };
                if (eql(word, "F")) return .{ .logical = false };
                return .other;
            },
            'A'...'Z' => {
                // A typed parameter, `LENGTH_MEASURE(…)`
                while (p.peek()) |n| {
                    if (n == '(') break;
                    p.at += 1;
                }
                _ = try p.list();
                return .other;
            },
            else => {
                // A number, `*` or `$`
                const from = p.at;
                while (p.peek()) |n| {
                    if (n == ',' or n == ')') break;
                    p.at += 1;
                }
                if (p.at == from) return error.Syntax;
                return .other;
            },
        }
    }

    fn peek(p: *const Parser) ?u8 {
        return if (p.at < p.text.len) p.text[p.at] else null;
    }

    fn expect(p: *Parser, c: u8) Error!void {
        if (p.peek() != c) return error.Syntax;
        p.at += 1;
    }
};

// --- the audit's own tests: the writer's text passes, each rule broken by an edit fails ---

/// A box's text, the audit's subject for the edits below.
const Subject = struct {
    body: Body,
    text: std.ArrayList(u8),
    /// The id a new entity takes.
    next: u32,

    fn box() !Subject {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var b = try primitives.box(testing.allocator, tol, 2, 3, 4, false, &diag);
        errdefer b.deinit();
        const written = try step_write.writeReported(testing.allocator, &.{&b});
        return .{ .body = b, .text = .fromOwnedSlice(written.text), .next = written.report.entities + 1 };
    }

    fn deinit(self: *Subject) void {
        self.body.deinit();
        self.text.deinit(testing.allocator);
    }

    /// The audit's verdict on the text as it is now.
    fn audited(self: *const Subject) !?Violation {
        return audit(testing.allocator, self.text.items, &.{&self.body});
    }

    /// The line of the `n`-th entity named `name` (from 0).
    fn line(self: *const Subject, name: []const u8, n: usize) ![]const u8 {
        var seen: usize = 0;
        var lines = std.mem.splitScalar(u8, self.text.items, '\n');
        while (lines.next()) |l| {
            const eq = std.mem.indexOfScalar(u8, l, '=') orelse continue;
            if (l[0] != '#' or !std.mem.startsWith(u8, l[eq + 1 ..], name) or l[eq + 1 + name.len] != '(') continue;
            if (seen == n) return l;
            seen += 1;
        }
        return error.TestUnexpectedResult;
    }

    /// The line of entity `ref` (`#id`).
    fn entity(self: *const Subject, ref: []const u8) ![]const u8 {
        var lines = std.mem.splitScalar(u8, self.text.items, '\n');
        while (lines.next()) |l| {
            if (std.mem.startsWith(u8, l, ref) and l.len > ref.len and l[ref.len] == '=') return l;
        }
        return error.TestUnexpectedResult;
    }

    /// Replaces `old` in the text, once, by `new`.
    fn replace(self: *Subject, old: []const u8, new: []const u8) !void {
        const at = std.mem.indexOf(u8, self.text.items, old) orelse return error.TestUnexpectedResult;
        try self.text.replaceRange(testing.allocator, at, old.len, new);
    }

    /// Adds the entity `#next=<entity>;` before the DATA section's end; its id.
    fn add(self: *Subject, text: []const u8) !u32 {
        const at = std.mem.lastIndexOf(u8, self.text.items, DATA_END).?;
        const id = self.next;
        self.next += 1;
        const new = try std.fmt.allocPrint(testing.allocator, "#{d}={s};\n", .{ id, text });
        defer testing.allocator.free(new);
        try self.text.insertSlice(testing.allocator, at, new);
        return id;
    }
};

/// `v` is a violation of `rule` whose message holds each of `words`.
fn expectViolation(v: ?Violation, rule: Rule, words: []const []const u8) !void {
    const found = v orelse {
        std.debug.print("no violation, {t} expected\n", .{rule});
        return error.TestUnexpectedResult;
    };
    errdefer std.debug.print("{t}: {s}\n", .{ found.rule, found.message() });
    try testing.expectEqual(rule, found.rule);
    for (words) |w| try testing.expect(std.mem.indexOf(u8, found.message(), w) != null);
}

/// The id of the entity on `line`.
fn idOf(line: []const u8) !u32 {
    return std.fmt.parseInt(u32, line[1..std.mem.indexOfScalar(u8, line, '=').?], 10);
}

/// The `k`-th reference on `line` (from 0, after its own id), as `#id`.
fn refOn(line: []const u8, k: usize) ![]const u8 {
    var at = std.mem.indexOfScalar(u8, line, '=').?;
    var seen: usize = 0;
    while (std.mem.indexOfScalarPos(u8, line, at + 1, '#')) |hash| {
        var end = hash + 1;
        while (std.ascii.isDigit(line[end])) end += 1;
        if (seen == k) return line[hash..end];
        seen += 1;
        at = hash;
    }
    return error.TestUnexpectedResult;
}

test "step audit: the writer's text of a box, a cylinder, a sphere, a cone, a hollow box and a body of parts keeps every rule" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var subject = try Subject.box();
    defer subject.deinit();
    try testing.expectEqual(@as(?Violation, null), try subject.audited());
    var cylinder = try primitives.cylinder(testing.allocator, tol, 2.5, 10, true, &diag);
    defer cylinder.deinit();
    try expectAudited(&cylinder);
    // Poles and an apex: degenerate edges, not written, which the loops close over
    var sphere = try primitives.sphere(testing.allocator, tol, 3, &diag);
    defer sphere.deinit();
    try expectAudited(&sphere);
    var cone = try primitives.cone(testing.allocator, tol, 2, 0, 3, false, &diag);
    defer cone.deinit();
    try expectAudited(&cone);
    // A void, its loops turned by their bounds; and a body of parts with voids, written by
    // its parts
    var outer = try helpers.box(.{ 0, 0, 0 }, .{ 4, 4, 4 });
    defer outer.deinit();
    var cavity = try helpers.box(.{ 1, 1, 1 }, .{ 3, 3, 3 });
    defer cavity.deinit();
    var hollow = try helpers.sound(&outer, &cavity, .difference);
    defer hollow.deinit();
    try expectAudited(&hollow);
    var apart = try helpers.box(.{ 6, 0, 0 }, .{ 7, 1, 1 });
    defer apart.deinit();
    var parts = try helpers.sound(&apart, &hollow, .@"union");
    defer parts.deinit();
    try testing.expect(!step_write.writesWhole(&parts));
    try expectAudited(&parts);
    // Two bodies in one file, counted together
    const two = try step_write.write(testing.allocator, &.{ &cylinder, &subject.body });
    defer testing.allocator.free(two);
    try testing.expectEqual(@as(?Violation, null), try audit(testing.allocator, two, &.{ &cylinder, &subject.body }));
}

test "step audit: an edge used once fails, the loop handed a copy of it" {
    // The first oriented edge refers to a new EDGE_CURVE between the same vertices on the
    // same curve: every loop still closes, but the edge and its copy are used once each
    var subject = try Subject.box();
    defer subject.deinit();
    // (The text's lines are copied before it changes)
    const oriented = try subject.line(Entity.oriented_edge, 0);
    // The edge's other use, by the face across it, is the other way round
    const other_way = if (std.mem.endsWith(u8, oriented, ".T.);")) "used 0 times forward and 1 backward" else "used 1 times forward and 0 backward";
    const old_oriented = try std.fmt.allocPrint(testing.allocator, "ORIENTED_EDGE('',*,*,{s},", .{try refOn(oriented, 0)});
    defer testing.allocator.free(old_oriented);
    const edge_ref = try testing.allocator.dupe(u8, try refOn(oriented, 0));
    defer testing.allocator.free(edge_ref);
    const edge_line = try subject.entity(edge_ref);
    const edge_entity = try testing.allocator.dupe(u8, edge_line[std.mem.indexOfScalar(u8, edge_line, '=').? + 1 .. edge_line.len - 1]);
    defer testing.allocator.free(edge_entity);
    const copy = try subject.add(edge_entity);
    const new_oriented = try std.fmt.allocPrint(testing.allocator, "ORIENTED_EDGE('',*,*,#{d},", .{copy});
    defer testing.allocator.free(new_oriented);
    try subject.replace(old_oriented, new_oriented);
    try expectViolation(try subject.audited(), .edge_use, &.{ edge_ref, "(EDGE_CURVE)", other_way, "once each way" });
}

test "step audit: an edge used twice the same way fails" {
    var subject = try Subject.box();
    defer subject.deinit();
    const oriented = try testing.allocator.dupe(u8, try subject.line(Entity.oriented_edge, 0));
    defer testing.allocator.free(oriented);
    const forward = std.mem.endsWith(u8, oriented, ".T.);");
    const flipped = try std.mem.replaceOwned(u8, testing.allocator, oriented, if (forward) ".T.);" else ".F.);", if (forward) ".F.);" else ".T.);");
    defer testing.allocator.free(flipped);
    try subject.replace(oriented, flipped);
    // Its loop no longer closes either; the edge's uses are said first
    try expectViolation(try subject.audited(), .edge_use, &.{ try refOn(oriented, 0), if (forward) "0 times forward and 2 backward" else "2 times forward and 0 backward" });
}

test "step audit: a loop that does not close fails, its middle edges swapped" {
    // The face's edges in another order: every edge used as before, the loop broken
    var subject = try Subject.box();
    defer subject.deinit();
    const loop = try subject.line(Entity.loop, 0);
    var id_buf: [16]u8 = undefined;
    const loop_ref = try std.fmt.bufPrint(&id_buf, "#{d}", .{try idOf(loop)});
    const a = try refOn(loop, 1);
    const b = try refOn(loop, 2);
    const original = try std.fmt.allocPrint(testing.allocator, "{s},{s}", .{ a, b });
    defer testing.allocator.free(original);
    const swapped = try std.fmt.allocPrint(testing.allocator, "{s},{s}", .{ b, a });
    defer testing.allocator.free(swapped);
    try subject.replace(original, swapped);
    try expectViolation(try subject.audited(), .loop_open, &.{ loop_ref, "does not close" });
}

test "step audit: a dangling reference fails" {
    var subject = try Subject.box();
    defer subject.deinit();
    const loop = try subject.line(Entity.loop, 0);
    const first = try refOn(loop, 0);
    const old = try std.fmt.allocPrint(testing.allocator, "('',({s},", .{first});
    defer testing.allocator.free(old);
    try subject.replace(old, "('',(#999999,");
    try expectViolation(try subject.audited(), .dangling_reference, &.{ "EDGE_LOOP", "refers to #999999, which no entity is" });
}

test "step audit: an unused vertex, an unreferenced entity, a reference of the wrong kind, a void turned and a count off each fail" {
    {
        var subject = try Subject.box();
        defer subject.deinit();
        const point = try subject.add("CARTESIAN_POINT('',(9.,9.,9.))");
        var entity_buf: [64]u8 = undefined;
        const vertex = try subject.add(try std.fmt.bufPrint(&entity_buf, "VERTEX_POINT('',#{d})", .{point}));
        var id_buf: [16]u8 = undefined;
        try expectViolation(try subject.audited(), .vertex_unused, &.{ try std.fmt.bufPrint(&id_buf, "#{d}", .{vertex}), "no edge's end" });
    }
    {
        var subject = try Subject.box();
        defer subject.deinit();
        _ = try subject.add("CARTESIAN_POINT('',(9.,9.,9.))");
        try expectViolation(try subject.audited(), .references, &.{ "CARTESIAN_POINT", "referred to by no entity" });
    }
    {
        // An oriented edge on a vertex
        var subject = try Subject.box();
        defer subject.deinit();
        const oriented = try subject.line(Entity.oriented_edge, 0);
        const vertex = try subject.line(Entity.vertex, 0);
        const old = try std.fmt.allocPrint(testing.allocator, "*,*,{s},", .{try refOn(oriented, 0)});
        defer testing.allocator.free(old);
        const new = try std.fmt.allocPrint(testing.allocator, "*,*,#{d},", .{try idOf(vertex)});
        defer testing.allocator.free(new);
        try subject.replace(old, new);
        try expectViolation(try subject.audited(), .wrong_kind, &.{ "(ORIENTED_EDGE)", "(VERTEX_POINT) where it takes EDGE_CURVE" });
    }
    {
        // The writer's hollow box, its void's orientation turned
        var outer = try helpers.box(.{ 0, 0, 0 }, .{ 4, 4, 4 });
        defer outer.deinit();
        var cavity = try helpers.box(.{ 1, 1, 1 }, .{ 3, 3, 3 });
        defer cavity.deinit();
        var hollow = try helpers.sound(&outer, &cavity, .difference);
        defer hollow.deinit();
        const text = try step_write.write(testing.allocator, &.{&hollow});
        defer testing.allocator.free(text);
        const at = std.mem.indexOf(u8, text, "=ORIENTED_CLOSED_SHELL(").?;
        const end = std.mem.indexOfScalarPos(u8, text, at, '\n').?;
        const line_turned = try std.mem.replaceOwned(u8, testing.allocator, text[at..end], ".F.);", ".T.);");
        defer testing.allocator.free(line_turned);
        const edited = try std.mem.replaceOwned(u8, testing.allocator, text, text[at..end], line_turned);
        defer testing.allocator.free(edited);
        try expectViolation(try audit(testing.allocator, edited, &.{&hollow}), .void_orientation, &.{ "ORIENTED_CLOSED_SHELL", "orientation .T." });
    }
    {
        // The box's text against a cylinder
        var subject = try Subject.box();
        defer subject.deinit();
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var cylinder = try primitives.cylinder(testing.allocator, tol, 2.5, 10, true, &diag);
        defer cylinder.deinit();
        try expectViolation(try audit(testing.allocator, subject.text.items, &.{&cylinder}), .count, &.{"the file has 6 ADVANCED_FACE, the bodies 4 faces"});
    }
}
