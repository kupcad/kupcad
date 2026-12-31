//! The boolean's fourth phase (docs/architecture.md §7.4 step 5, KNOWLEDGE §7; Mäntylä's
//! selection, Stroud p.137, SolveSpace's `KeepRegion`): which fragments make the result,
//! by the operation, the operand a fragment is of and its class. Of two coincident
//! fragments (`on_same` or `on_opposite`) one alone is ever kept, so a face both operands
//! have is made once: the first operand's when the two faces are in one plane (the table
//! below), else the pair's representative (`classify.Classified.represents`, the copy whose
//! face holds the region more closely), the second operand's turned where the table keeps
//! a first operand's opposite one. A region kept whose two copies on two planes only the
//! operands' order tells apart is refused (`run`, `at_tolerance`):
//!
//! | class        | union      | difference          | intersection |
//! |--------------|------------|---------------------|--------------|
//! | `a` outside  | keep       | keep                | drop         |
//! | `a` inside   | drop       | drop                | keep         |
//! | `a` on_same  | keep       | drop                | keep         |
//! | `a` opposite | drop       | keep                | drop         |
//! | `b` outside  | keep       | drop                | drop         |
//! | `b` inside   | drop       | keep, turned inward | keep         |
//! | `b` on_*     | drop       | drop                | drop         |

const std = @import("std");
const classify = @import("classify.zig");
const imprint = @import("imprint.zig");
const pave = @import("pave.zig");
const diagnostics = @import("../diagnostics.zig");
const canonical = @import("../geometry/canonical.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Class = classify.Class;
const Diagnostics = diagnostics.Diagnostics;

pub const Op = enum { @"union", difference, intersection };

pub const Keep = enum {
    drop,
    keep,
    /// Kept facing the other way: `b`'s inside of a difference bounds the cut.
    flip,
};

/// What becomes of a fragment of `operand` (0: `a`, 1: `b`) of class `class` in `op`.
pub fn keep(op: Op, operand: u1, class: Class) Keep {
    if (operand == 0) return switch (op) {
        .@"union" => if (class == .outside or class == .on_same) .keep else .drop,
        .difference => if (class == .outside or class == .on_opposite) .keep else .drop,
        .intersection => if (class == .inside or class == .on_same) .keep else .drop,
    };
    return switch (op) {
        .@"union" => if (class == .outside) .keep else .drop,
        .difference => if (class == .inside) .flip else .drop,
        .intersection => if (class == .inside) .keep else .drop,
    };
}

/// How a region both operands' faces hold faces for `op` to drop both copies: opposite ways for a
/// union and an intersection, alike for a difference, whose second operand is turned over.
pub fn cancels(op: Op) pave.Facing {
    return if (keep(op, 0, .on_same) == .drop) .alike else .opposite;
}

/// Each fragment's fate, by index; owned by `allocator`. A coincident region kept whose
/// two copies only the operands' order tells apart (`classify.Classified.tied`, two planes
/// holding it alike to the largest band) is refused (D27, `at_tolerance`): the copy kept
/// joins its own face's other fragments, so either choice makes the result hang on the
/// operands' order (find jl). A dropped region decides nothing and is not refused.
pub fn run(allocator: std.mem.Allocator, op: Op, fragments: *const imprint.Fragments, classes: []const classify.Classified, tol: Tolerance, diag: *Diagnostics) diagnostics.Error![]Keep {
    const out = try allocator.alloc(Keep, classes.len);
    errdefer allocator.free(out);
    for (fragments.items.items, classes, out) |fragment, c, *k| {
        k.* = keepClassified(op, fragment.operand, c);
        const tied = c.tied orelse continue;
        if (keep(op, 0, c.class) == .drop) continue;
        return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, fragment.face), .label = "a region of both operands' faces on two planes, which hold it alike to rounding and tie but by the operands' order, the planes' farthest corners apart by", .measured = tied, .threshold = canonical.largestBand(tol) });
    }
    return out;
}

/// `keep`, a coincident pair kept by its representative: the representative takes the
/// first operand's row (the second operand's turned to face as the first's would), the
/// other is dropped.
fn keepClassified(op: Op, operand: u1, c: classify.Classified) Keep {
    if (c.class != .on_same and c.class != .on_opposite) return keep(op, operand, c.class);
    if (!c.represents) return .drop;
    const kept = keep(op, 0, c.class);
    return if (kept == .keep and operand == 1 and c.class == .on_opposite) .flip else kept;
}
