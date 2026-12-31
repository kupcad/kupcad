//! What every operation takes and reports (docs/architecture.md §4.1): the error set, the
//! `Diagnostics` an operation fills with findings that name the entity and the measured
//! value (Zig errors carry no payload), the `Limits` that bound every loop a bad input could
//! lengthen, the `Options` every operation has in common (tolerance, limits, a cancel flag,
//! a `Parallel`, a trace directory), and the input checks at the boundary.

const std = @import("std");
const Tolerance = @import("tolerance.zig").Tolerance;
const Parallel = @import("parallel.zig").Parallel;

/// The order of the refusals of one set of decisions (`Code.outranks`, `Refusals`): features
/// nearer than the minimum feature size, which no decision of the tolerance holds
/// consistently (`below_feature_size`), and the operands at two tolerances
/// (`mixed_tolerance`); the particular forms of that nearness at one merged vertex (a ball
/// past the zone, `gap_too_large`) and along one edge (a point in an end's strip, an edge
/// too short to split where it is met, `edge_too_short`); a result one shell cannot hold or
/// a face narrower than the zone, refused by design (`pinched`, `sliver_face`); and last a
/// distance at the tolerance to rounding (`at_tolerance`, D27), which says only that one
/// decision could go either way, where a clear one holds whatever order the set is asked
/// in (`overlap.closer`'s pair farthest inside its limit, 2026-12-10). The order of the
/// boolean's closed list of refusals (`pipeline.REFUSALS`), its band moved last.
pub const REFUSAL_PRECEDENCE = [_]Code{ .below_feature_size, .mixed_tolerance, .gap_too_large, .edge_too_short, .pinched, .sliver_face, .at_tolerance };

/// How an operation fails. The class is the error; the entity and the numbers are in the
/// `Diagnostics`.
pub const Error = error{
    /// An argument the operation can't take: not a number, not positive, an empty list, a
    /// range the wrong way round, a tolerance that isn't one, a body that fails the
    /// structural checker, a model too large for its tolerance.
    InvalidInput,
    /// The inputs are a degenerate configuration the operation can't resolve (a zero-length
    /// edge to sweep, a face of no area).
    Degenerate,
    /// The result has no representation in Locus's geometry (a non-uniform scale of an
    /// analytic surface).
    NotRepresentable,
    /// An edge too short to split (its shrunk range under `2·xsect`).
    TooSmallEdge,
    /// An intersection the tracer could not complete.
    IntersectionFailed,
    /// The result failed the checker: the findings say which rule and entity.
    NotValid,
    /// A scheduled capability not built yet (the milestone is in the finding).
    NotImplemented,
    /// A `Limits` bound was reached.
    LimitExceeded,
    /// The host's cancel flag was set; the inputs are untouched and nothing stays allocated.
    Canceled,
    OutOfMemory,
};

/// What a finding is about.
pub const EntityKind = enum(u8) { none, vertex, edge, coedge, loop, face, shell, body, curve, surface, argument };

/// The checker's structural failures are `error.NotValid` with the finding.
pub const EntityRef = struct {
    kind: EntityKind = .none,
    index: u32 = 0,

    pub const none: EntityRef = .{};

    pub fn of(kind: EntityKind, index: anytype) EntityRef {
        return .{ .kind = kind, .index = @intCast(index) };
    }
};

pub const Severity = enum(u8) { warning, failure };

/// The named rules and conditions a finding reports; `describe` is their text. The
/// checker's rules join this list as they are written.
pub const Code = enum(u16) {
    not_finite,
    not_positive,
    empty_input,
    range_reversed,
    bad_tolerance,
    too_large_for_tolerance,
    limit_exceeded,
    not_implemented,
    // A walk of the body's lists (`corrupt`)
    list_corrupt,
    // The checker's structural rules (topology/check.zig, §9.1)
    index_out_of_range,
    next_prev_not_reciprocal,
    partner_not_reciprocal,
    partner_same_sense,
    loop_not_connected,
    loop_not_closed,
    loop_empty,
    coedge_loop_disagrees,
    edge_coedge_count,
    degenerate_edge_vertices,
    edge_range_reversed,
    vertex_coedge_not_leaving,
    vertex_coedge_missing,
    shell_list_not_closed,
    shell_kind_disagrees,
    face_shell_disagrees,
    loop_face_disagrees,
    face_without_loop,
    face_shell_count,
    unreached,
    euler_poincare,
    // Orientation
    open_edge_in_closed_shell,
    // Geometric
    not_orthonormal,
    vertex_off_curve,
    degenerate_edge_not_point,
    edge_too_short,
    gap_order,
    gap_too_large,
    edge_off_surface,
    pcurve_off_edge,
    pcurve_outside_box,
    pcurves_disjoint,
    uv_box_outside_domain,
    uv_box_wraps,
    loop_winding,
    shell_inside_out,
    vertices_too_close,
    sliver_face,
    seam_flag,
    // Global (level 2)
    hole_outside_outer,
    redundant_topology,
    singular_vertex,
    faces_overlap,
    faces_intersect,
    shell_overlaps,
    // Booleans (boolean/)
    imprint_unmatched,
    unclassified,
    nearly_coplanar,
    solids_touch,
    pinched,
    at_tolerance,
    below_feature_size,
    mixed_tolerance,
    features_near,
    // Triangulation (mesh/triangulate.zig)
    ring_starts,
    ring_too_small,
    not_simple,

    pub fn describe(self: Code) []const u8 {
        return switch (self) {
            .not_finite => "is not a finite number",
            .not_positive => "must be positive",
            .empty_input => "is empty",
            .range_reversed => "must start before it ends",
            .bad_tolerance => "is not a valid tolerance (every field finite and positive, xsect at least zone)",
            .too_large_for_tolerance => "is too large for the tolerance: zone must be at least the extent times 1e-12",
            .limit_exceeded => "went past a limit",
            .not_implemented => "is not implemented yet",
            .list_corrupt => "has a list a walk cannot follow: a cycle longer than its list, or a link into another one",
            .index_out_of_range => "refers to an entity that is not there",
            .next_prev_not_reciprocal => "has a next whose prev is another",
            .partner_not_reciprocal => "has a partner that is not its own, or on another edge",
            .partner_same_sense => "runs the same way as its partner (its shell is regular, not oriented)",
            .loop_not_connected => "ends where the next coedge does not start",
            .loop_not_closed => "does not close",
            .loop_empty => "has neither coedges nor a vertex",
            .coedge_loop_disagrees => "names a loop it is not in",
            .edge_coedge_count => "has not one or two coedges (its shell is irregular)",
            .degenerate_edge_vertices => "is degenerate without start == end, or the reverse",
            .edge_range_reversed => "has its range the wrong way round",
            .vertex_coedge_not_leaving => "names a coedge that does not leave it",
            .vertex_coedge_missing => "names no coedge, yet an edge uses it",
            .shell_list_not_closed => "has a list of shells or faces that does not end",
            .shell_kind_disagrees => "has a kind its body's kind does not hold: a solid's shells are outer or void, a sheet's are sheets",
            .face_shell_disagrees => "names a shell it is not in",
            .loop_face_disagrees => "names a face it is not in",
            .face_without_loop => "has no loop",
            .face_shell_count => "is in another number of shells than one",
            .unreached => "is live, yet the walk from the body's shells through their faces and loops never reaches it",
            .euler_poincare => "fails Euler–Poincaré: V − E + F − (L − F) is not 2(1 − G) for a whole G ≥ 0",
            .open_edge_in_closed_shell => "has one coedge in a closed shell (the shell is oriented, not closed)",
            .not_orthonormal => "has a frame, axes or a direction not unit and orthogonal to rounding (the measured value is how far off)",
            .vertex_off_curve => "has a vertex off its curve's end",
            .degenerate_edge_not_point => "is degenerate but not a point",
            .edge_too_short => "is shorter than the minimum feature size",
            .gap_order => "has a gap larger than its vertex's",
            .gap_too_large => "has a gap past the zone",
            .edge_off_surface => "does not lie on a face's surface",
            .pcurve_off_edge => "has a pcurve that does not lift onto its edge",
            .pcurve_outside_box => "has a pcurve that leaves its face's UV box",
            .pcurves_disjoint => "has a pcurve that does not join the one before it in UV",
            .uv_box_outside_domain => "has a UV box outside its surface's domain",
            .uv_box_wraps => "has a UV box wider than its surface's period",
            .loop_winding => "runs the wrong way round in UV: an outer loop is counter-clockwise about the outward normal, a hole clockwise",
            .shell_inside_out => "has its loops wound inward: its signed volume has the wrong sign",
            .vertices_too_close => "is within the zone of another vertex",
            .sliver_face => "is a sliver: its area (the measured value) is within the zone times half its perimeter (the limit), as a strip narrower than the zone is",
            .seam_flag => "is flagged a seam between faces that are not one curved surface, or is not flagged one where they are",
            .hole_outside_outer => "has a hole loop that is not inside its outer loop, or is inside another hole",
            .redundant_topology => "could be merged: its two faces lie on one surface the same way, or are one face",
            .singular_vertex => "is singular: the faces about it are not one fan (a solid touching itself at a point)",
            .faces_overlap => "lies under more than one face of the sheet, or under a face facing the other way",
            .faces_intersect => "meets another face of the body away from the two faces' boundaries, passing through it or lying on it (the measured value is the other face)",
            .imprint_unmatched => "was split where the operands' interferences found no point (its pieces and its neighbours' would not meet)",
            .nearly_coplanar => "lies parallel to a face of the other operand a hair from its plane (the measured distance), not in it: the result has faces as thin as that",
            .pinched => "would touch itself inside one solid along a line, at a point or over an area (a pocket meeting a face it was cut from, a fin of no thickness, a void touching its outer shell or another void), which one solid cannot hold: refused by design",
            .at_tolerance => "is at a limit of the tolerance to within rounding (the measured value against the limit), neither within it nor past it: what is decided by it could go either way, so it is refused; change the size or the place by more than the rounding",
            .below_feature_size => "are features within the intersection tolerance of each other away from where they meet (the measured value against its limit), closer than twice the tolerance, where being within it is not transitive, so no result holds them consistently; move them apart by the tolerance",
            .features_near => "comes within twice the intersection tolerance of a feature of the body it does not meet (the measured distance): a boolean reaching both there refuses them, features below its minimum size (`below_feature_size`)",
            .mixed_tolerance => "is valid at its own tolerance but not at the boolean's, the larger of the operands' (the measured value is its zone, the threshold the boolean's): features of it closer than that are one feature to the boolean; build the operands at one tolerance",
            .solids_touch => "is where two solids of the result touch along a line: one edge for each, at one place",
            .unclassified => "has a piece that lies on the other operand's boundary but on none of its faces in this face's plane, so it is neither inside nor outside",
            .shell_overlaps => "lies where the body's other shells put this much material, not none (an outer shell) or one (a void)",
            .ring_starts => "do not begin at 0, rise, and end at the point count",
            .ring_too_small => "has fewer than three points",
            .not_simple => "is not simple: its rings cross or touch, or repeat a point",
        };
    }

    /// Whether a refusal with this code is reported before one with `other` where both are
    /// refusals of one set of decisions no order ranks (`Refusals`). First a fault, a guard
    /// or a limit (every code `REFUSAL_PRECEDENCE` does not list): it holds whatever else
    /// the set decides and is never hidden behind a refusal. Then the refusals in
    /// `REFUSAL_PRECEDENCE`'s order, the configuration the tolerance cannot resolve before
    /// a result refused by design, D27's band last. Codes ranked alike by the list (the
    /// faults) go by their order here, so of two codes one is always first.
    pub fn outranks(self: Code, other: Code) bool {
        const x = precedence(self);
        const y = precedence(other);
        return x < y or (x == y and @backingInt(self) < @backingInt(other));
    }

    fn precedence(self: Code) usize {
        for (REFUSAL_PRECEDENCE, 1..) |c, i| if (c == self) return i;
        return 0;
    }
};

/// The longest label a finding carries: each is a literal in the source, at most this long
/// (source_test.zig holds every literal but the descriptions here to it).
pub const MAX_LABEL_BYTES = 256;
/// The longest a number of a finding formats to (`{d}` of any f64: the smallest subnormal's,
/// its digits after the point, is the longest; diagnostics_test.zig formats it).
const NUMBER_BYTES = 340;
/// The words and the entity `Finding.format` puts about the label, the description and the
/// numbers, at most ("warning: ", the spaces, " (surface 4294967295)", ": ", " against ").
const FORMAT_WORDS = 64;
/// The longest a finding formats to, so a host's buffer for one never cuts it (KupCAD's
/// driver keeps the last failure's message whole: one cut at 256 bytes ended "…refused by
/// de", research/manifold-parity.md).
pub const MAX_FINDING_BYTES = MAX_LABEL_BYTES + longestDescription() + 2 * NUMBER_BYTES + FORMAT_WORDS;

/// The least `zone / magnitude` a body may have (the magnitude its largest coordinate):
/// about 64 ulp of the coordinate, with a digit of margin over `f64`'s spacing.
pub const SCALE_GUARD: f64 = 1e-12;

fn longestDescription() usize {
    @setEvalBranchQuota(10_000);
    var longest: usize = 0;
    for (std.enums.values(Code)) |c| longest = @max(longest, c.describe().len);
    return longest;
}

/// One thing an operation found: a rule or condition, the entity it concerns, and the
/// measured value against the threshold it failed. `label` names an argument (a static
/// string, never allocated, at most `MAX_LABEL_BYTES`).
pub const Finding = struct {
    code: Code,
    severity: Severity = .failure,
    entity: EntityRef = .none,
    label: []const u8 = "",
    measured: f64 = 0,
    threshold: f64 = 0,

    pub fn format(self: Finding, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.severity == .warning) try writer.writeAll("warning: ");
        if (self.label.len > 0) {
            try writer.print("{s} {s}", .{ self.label, self.code.describe() });
        } else {
            try writer.print("{s} {s}", .{ @tagName(self.entity.kind), self.code.describe() });
        }
        if (self.entity.kind != .none and self.entity.kind != .argument) try writer.print(" ({s} {d})", .{ @tagName(self.entity.kind), self.entity.index });
        if (self.measured != 0 or self.threshold != 0) try writer.print(": {d} against {d}", .{ self.measured, self.threshold });
    }
};

/// The findings of an operation, in the order they were made. `init` allocates nothing; a
/// finding that can't be recorded is `error.OutOfMemory`.
pub const Diagnostics = struct {
    allocator: std.mem.Allocator,
    findings: std.ArrayList(Finding) = .empty,

    pub fn init(allocator: std.mem.Allocator) Diagnostics {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Diagnostics) void {
        self.findings.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn clear(self: *Diagnostics) void {
        self.findings.clearRetainingCapacity();
    }

    pub fn add(self: *Diagnostics, finding: Finding) Error!void {
        self.findings.append(self.allocator, finding) catch return error.OutOfMemory;
    }

    /// Records `finding` as a failure and gives back `err` to return: `return diag.fail(err,
    /// .{ ... })`.
    pub fn fail(self: *Diagnostics, err: Error, finding: Finding) Error {
        var f = finding;
        f.severity = .failure;
        self.add(f) catch |e| return e;
        return err;
    }

    pub fn warn(self: *Diagnostics, finding: Finding) Error!void {
        var f = finding;
        f.severity = .warning;
        try self.add(f);
    }

    pub fn failures(self: *const Diagnostics) usize {
        return self.count(.failure);
    }

    pub fn warnings(self: *const Diagnostics) usize {
        return self.count(.warning);
    }

    fn count(self: *const Diagnostics, severity: Severity) usize {
        var n: usize = 0;
        for (self.findings.items) |f| n += @intFromBool(f.severity == severity);
        return n;
    }

    /// The first failure, which is what an error names.
    pub fn first(self: *const Diagnostics) ?Finding {
        for (self.findings.items) |f| if (f.severity == .failure) return f;
        return null;
    }

    /// Every finding, one per line.
    pub fn format(self: *const Diagnostics, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        for (self.findings.items) |f| {
            try f.format(writer);
            try writer.writeByte('\n');
        }
    }
};

/// The refusals of one set of decisions no order ranks (every pair of faces of the operands
/// asked in one place, a tied group of crossings), gathered as the set is decided, and the
/// one an operation reports: the first by `Code.outranks`. Taken as the first found, the
/// code was the order's: the order the set was asked in, which the operands' storage order
/// sets, so the same operands renumbered were refused `at_tolerance` and
/// `below_feature_size`, or `edge_too_short` and `below_feature_size` (the edge matrix's
/// renumbered-operand move, 2026-12-13: plates nudged, a face along a gapped solid, a box at
/// an edge off its top's plane, a run on two tied lines). OCCT's pave filler likewise
/// decides an interference class's pairs on their own and collects their alerts in its
/// report before it stops (`BOPAlgo_Options::AddError`, `HasErrors` after each class).
/// Of refusals of one code the first gathered is kept: its entity and measure are the
/// order's, its code is not.
pub const Refusals = struct {
    kept: ?Refusal = null,

    const Refusal = struct { err: Error, finding: Finding };

    /// The findings' count before a decision of the set is asked, for `caught`.
    pub fn mark(diag: *const Diagnostics) usize {
        return diag.findings.items.len;
    }

    /// A refusal decided by the set's own code: `err` with `finding`.
    pub fn add(self: *Refusals, err: Error, finding: Finding) void {
        var f = finding;
        f.severity = .failure;
        if (self.kept) |k| if (!f.code.outranks(k.finding.code)) return;
        self.kept = .{ .err = err, .finding = f };
    }

    /// `err`, returned by a decision of the set asked when `diag` held `at` findings
    /// (`mark`): its failure taken out of `diag` and gathered (the warnings stay). An error
    /// with no failure (out of memory, canceled) refuses nothing and is returned.
    pub fn caught(self: *Refusals, diag: *Diagnostics, at: usize, err: Error) Error!void {
        if (err == error.OutOfMemory or err == error.Canceled) return err;
        var failure: ?Finding = null;
        var kept = at;
        for (diag.findings.items[at..]) |f| {
            if (f.severity == .failure) {
                failure = f;
                continue;
            }
            diag.findings.items[kept] = f;
            kept += 1;
        }
        diag.findings.shrinkRetainingCapacity(kept);
        self.add(err, failure orelse return err);
    }

    /// Whether a refusal was gathered.
    pub fn any(self: *const Refusals) bool {
        return self.kept != null;
    }

    /// The refusal reported, when the set gathered one: its error, its finding in `diag`.
    pub fn settle(self: *const Refusals, diag: *Diagnostics) Error!void {
        const k = self.kept orelse return;
        return diag.fail(k.err, k.finding);
    }
};

/// `Refusals` for an error set whose refusals carry no finding yet (the 2D overlay's and
/// its welder's, which their caller names, `overlay.refusal`): of the errors a set of
/// decisions gathers, the one whose code (`code_of`) outranks the others' by
/// `Code.outranks` is kept, so the error does not hang on which decision was asked first.
/// An out-of-memory error refuses nothing and is returned at once.
pub fn Outranking(comptime E: type, comptime code_of: fn (E) Code) type {
    return struct {
        kept: ?E = null,

        /// `err`, returned by a decision of the set, gathered.
        pub fn caught(self: *@This(), err: E) E!void {
            if (err == error.OutOfMemory) return err;
            if (self.kept) |k| if (!code_of(err).outranks(code_of(k))) return;
            self.kept = err;
        }

        /// The error kept, when the set gathered one.
        pub fn settle(self: *const @This()) E!void {
            if (self.kept) |k| return k;
        }
    };
}

/// The bounds on every iteration a bad input could lengthen. The loops are bounded by
/// construction; these make the bounds explicit and the host's to set (KupCAD's
/// `max_newton_trials` and `max_marching_steps` are two of them).
pub const Limits = struct {
    /// Newton steps for one projection or root.
    newton_trials: u32 = 50,
    /// Steps of one marched intersection curve.
    marching_steps: u32 = 500,
    /// Depth of recursive subdivision (curve–surface intersection, bounds).
    subdivision_depth: u32 = 64,
    /// Points a curve fit may use.
    fit_points: u32 = 4096,
    /// Faces one body may have.
    faces_per_body: u32 = 1 << 20,
    /// Entities of one kind one arena may hold.
    entities_per_arena: u32 = 1 << 31,

    pub fn isValid(self: Limits) bool {
        return self.newton_trials > 0 and self.marching_steps > 0 and self.subdivision_depth > 0 and
            self.fit_points > 0 and self.faces_per_body > 0 and self.entities_per_arena > 0;
    }
};

/// What every operation takes besides its inputs. Each operation's own options struct
/// A trace sink (§12): the host receives the body after each phase of an operation as its
/// JSON, with the operation's and the phase's names (`transform`, `mapped`), and keeps what
/// it wants (a file per phase, `kupcad dev brep-trace`); Locus writes no files itself. The
/// text is the sink's to read during the call only.
pub const Trace = struct {
    context: ?*anyopaque = null,
    write: *const fn (context: ?*anyopaque, operation: []const u8, phase: []const u8, body_json: []const u8) void,
};

/// holds one of these as `common`.
pub const Options = struct {
    /// The tolerance to work at; null: the bodies' own (merged for two).
    tolerance: ?Tolerance = null,
    limits: Limits = .{},
    /// Set by the host to stop the operation: checked between phases and every few hundred
    /// inner steps; the operation then returns `error.Canceled` with its inputs untouched
    /// and nothing allocated.
    cancel: ?*const std.atomic.Value(bool) = null,
    /// How to split independent work over threads; null: serial.
    parallel: ?Parallel = null,
    /// Where the body after each phase goes (§12), as JSON; null: no trace.
    trace: ?Trace = null,

    /// `error.Canceled` when the host has set the flag.
    pub fn checkCancel(self: *const Options) Error!void {
        if (self.cancel) |flag| if (flag.load(.acquire)) return error.Canceled;
    }
};

/// The checks at the boundary of every operation: a violation is `error.InvalidInput`
/// with a finding naming the argument, never an assertion (README rule 9).
pub const input = struct {
    pub fn finite(diag: *Diagnostics, label: []const u8, value: f64) Error!void {
        if (!(value - value == 0)) return diag.fail(error.InvalidInput, .{ .code = .not_finite, .entity = .{ .kind = .argument }, .label = label, .measured = value });
    }

    pub fn positive(diag: *Diagnostics, label: []const u8, value: f64) Error!void {
        try finite(diag, label, value);
        if (!(value > 0.0)) return diag.fail(error.InvalidInput, .{ .code = .not_positive, .entity = .{ .kind = .argument }, .label = label, .measured = value });
    }

    pub fn range(diag: *Diagnostics, label: []const u8, t0: f64, t1: f64) Error!void {
        try finite(diag, label, t0);
        try finite(diag, label, t1);
        if (!(t0 < t1)) return diag.fail(error.InvalidInput, .{ .code = .range_reversed, .entity = .{ .kind = .argument }, .label = label, .measured = t0, .threshold = t1 });
    }

    pub fn nonEmpty(diag: *Diagnostics, label: []const u8, len: usize) Error!void {
        if (len == 0) return diag.fail(error.InvalidInput, .{ .code = .empty_input, .entity = .{ .kind = .argument }, .label = label });
    }

    pub fn tolerance(diag: *Diagnostics, tol: Tolerance) Error!void {
        if (!tol.isValid()) return diag.fail(error.InvalidInput, .{ .code = .bad_tolerance, .entity = .{ .kind = .argument }, .label = "tolerance", .measured = tol.zone, .threshold = tol.xsect });
    }

    /// The scale guard on an argument (§12): `f64` carries about 16 digits, so a zone
    /// below the largest coordinate times 1e-12 is under the spacing of the coordinates.
    /// The checker applies the same rule to every body at its geometric level
    /// (`too_large_for_tolerance` on the body), so a built, loaded or moved body is caught
    /// there; this is for sizes and offsets before anything is built.
    pub fn scale(diag: *Diagnostics, magnitude: f64, tol: Tolerance) Error!void {
        if (pastScale(magnitude, tol)) return diag.fail(error.InvalidInput, .{ .code = .too_large_for_tolerance, .entity = .{ .kind = .body }, .label = "the model", .measured = magnitude, .threshold = tol.zone / SCALE_GUARD });
    }
};

/// Whether coordinates of `magnitude`, or one that is no number, are past the scale guard
/// (`input.scale` refuses them).
pub fn pastScale(magnitude: f64, tol: Tolerance) bool {
    return !(tol.zone >= magnitude * SCALE_GUARD);
}

/// A body's tables' errors as the operation's.
pub fn tooMany(diag: *Diagnostics, err: error{ OutOfMemory, TooMany }) Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooMany => diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = "entities" }),
    };
}

/// `error.NotValid` with a finding, for a body whose lists a walk could not follow
/// (`traverse.Error.Corrupt`: a cycle longer than its list, a link into another one),
/// naming what was walked (`list_corrupt`: the checker's own rules, such as
/// `loop_not_closed`, name the fault exactly); every operation's one report of it.
pub fn corrupt(diag: *Diagnostics, label: []const u8) Error {
    return diag.fail(error.NotValid, .{ .code = .list_corrupt, .label = label });
}

/// `error.LimitExceeded` with a finding, for a loop that reached its bound.
pub fn limitExceeded(diag: *Diagnostics, label: []const u8, reached: usize, limit: usize) Error {
    return diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = label, .measured = @floatFromInt(reached), .threshold = @floatFromInt(limit) });
}

/// `error.NotImplemented` with a finding naming the milestone that adds it.
pub fn notImplemented(diag: *Diagnostics, label: []const u8, milestone: u8) Error {
    return diag.fail(error.NotImplemented, .{ .code = .not_implemented, .label = label, .threshold = @floatFromInt(milestone) });
}
