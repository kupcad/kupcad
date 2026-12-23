//! `kupcad dev brep-corpus` (MILESTONES.md, "Refusal rate on a realistic-parts corpus",
//! M5 entry gate): every part of the corpus (core/bench/brep-corpus and the examples) built
//! on the B-Rep engine as `brep-readiness` builds it, each sorted into a bucket by what
//! came of it, and the buckets counted, so a milestone's exit compares its refusal rate
//! with the baseline's (core/bench/brep-corpus/BASELINE.txt).
//!
//! The buckets: made; refused in scope (a Locus refusal code the milestone's kernel must
//! decide, `at_tolerance`, `below_feature_size`, `gap_too_large`, ...); `pinched`, counted
//! apart, since it is a policy (Leo 2026-12-13); out of scope (what the engine does not have
//! yet, `curved_boolean` and the like, Locus's `not_implemented`, and every swept part until
//! M6 joins, marked `# @corpus swept` in its script); and other (a script that fails for a
//! reason of its own, such as a model that is a sketch). The summary names each part of
//! `other` known to be there (KNOWN_OTHER, with its note) and counts the rest as unowned.

const std = @import("std");
const locus = @import("locus");
const kernel = @import("../../kernel/kernel.zig");
const readiness = @import("brep_readiness.zig");

/// A line of a script marking it swept, out of scope until M6.
const SWEPT_MARK = "# @corpus swept";
/// What a Locus refusal's message starts with, then `<operation> failed: <finding>`.
const LOCUS_PREFIX = "GeometryError: ";
/// What an engine's missing feature's message starts with.
const MISSING_PREFIX = "NotImplementedError: ";
/// The reason given every swept part.
const SWEPT_REASON = "swept (M6)";
/// Parts known to land in `other` for a reason that is no kernel failure, each with its
/// owner's note, so the summary tells them from an unowned failure. A part not listed
/// here in `other` is unowned and counted as such.
const KNOWN_OTHER = [_]struct { path: []const u8, note: []const u8 }{
    .{ .path = "examples/cup.kup", .note = "a 2D example: its model is a Sketch, which STEP (solids only) can't hold; not a kernel failure" },
};

pub const Bucket = enum {
    made,
    in_scope,
    pinched,
    out_of_scope,
    other,

    pub fn label(self: Bucket) []const u8 {
        return switch (self) {
            .made => "made",
            .in_scope => "refused in scope",
            .pinched => "pinched",
            .out_of_scope => "out of scope",
            .other => "other",
        };
    }
};

/// What a part came to: its bucket and, refused, why (a Locus code's or a feature's tag),
/// with the operation refused where the message names one.
pub const Verdict = struct {
    bucket: Bucket,
    /// Owned; empty for a part made.
    reason: []u8,
    /// Owned: the operation a Locus refusal names (`union`, `extrude`, ...).
    operation: ?[]u8 = null,

    pub fn deinit(self: *Verdict, allocator: std.mem.Allocator) void {
        allocator.free(self.reason);
        if (self.operation) |o| allocator.free(o);
        self.* = undefined;
    }
};

pub const Result = struct {
    path: []const u8,
    verdict: Verdict,
};

/// Whether the script marks itself swept.
pub fn isSwept(source: []const u8) bool {
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        if (std.mem.eql(u8, std.mem.trimEnd(u8, line, " \r"), SWEPT_MARK)) return true;
    }
    return false;
}

/// The part's bucket from its outcome on the B-Rep engine.
pub fn classify(allocator: std.mem.Allocator, outcome: readiness.Outcome, swept: bool) !Verdict {
    if (swept) return .{ .bucket = .out_of_scope, .reason = try allocator.dupe(u8, SWEPT_REASON) };
    const message = switch (outcome) {
        .builds => return .{ .bucket = .made, .reason = try allocator.dupe(u8, "") },
        .failed => |err| return .{ .bucket = .other, .reason = try allocator.dupe(u8, @errorName(err)) },
        .refused => |message| message,
    };
    if (std.mem.startsWith(u8, message, MISSING_PREFIX)) {
        if (featureOf(message)) |feature| return .{ .bucket = .out_of_scope, .reason = try allocator.dupe(u8, @tagName(feature)) };
        return .{ .bucket = .out_of_scope, .reason = try allocator.dupe(u8, "not_implemented") };
    }
    if (std.mem.startsWith(u8, message, LOCUS_PREFIX)) {
        if (codeOf(message)) |code| {
            const bucket: Bucket = switch (code) {
                .pinched => .pinched,
                .not_implemented => .out_of_scope,
                else => .in_scope,
            };
            const rest = message[LOCUS_PREFIX.len..];
            const reason = try allocator.dupe(u8, @tagName(code));
            errdefer allocator.free(reason);
            const end = std.mem.indexOf(u8, rest, " failed: ") orelse return .{ .bucket = bucket, .reason = reason };
            return .{ .bucket = bucket, .reason = reason, .operation = try allocator.dupe(u8, rest[0..end]) };
        }
    }
    // The message's first line, whatever else it is
    const line = message[0 .. std.mem.indexOfScalar(u8, message, '\n') orelse message.len];
    return .{ .bucket = .other, .reason = try allocator.dupe(u8, line) };
}

/// The Locus code whose description the message holds (a finding is its label, then the
/// code's description); the longest such, since one description may hold another.
fn codeOf(message: []const u8) ?locus.diagnostics.Code {
    var best: ?locus.diagnostics.Code = null;
    var best_len: usize = 0;
    for (std.enums.values(locus.diagnostics.Code)) |code| {
        const text = code.describe();
        if (text.len > best_len and std.mem.indexOf(u8, message, text) != null) {
            best = code;
            best_len = text.len;
        }
    }
    return best;
}

/// The engine's missing feature the message names.
fn featureOf(message: []const u8) ?kernel.Feature {
    var best: ?kernel.Feature = null;
    var best_len: usize = 0;
    for (std.enums.values(kernel.Feature)) |feature| {
        const text = feature.describe();
        if (text.len > best_len and std.mem.indexOf(u8, message, text) != null) {
            best = feature;
            best_len = text.len;
        }
    }
    return best;
}

/// A line per part, then each bucket's count and each reason's within it: the baseline's
/// text.
pub fn writeReport(allocator: std.mem.Allocator, out: *std.Io.Writer, results: []const Result) !void {
    var counts = std.enums.EnumArray(Bucket, usize).initFill(0);
    for (results) |r| {
        counts.getPtr(r.verdict.bucket).* += 1;
        if (r.verdict.bucket == .made) {
            try out.print("{s}: made\n", .{r.path});
        } else if (r.verdict.operation) |operation| {
            try out.print("{s}: {s}: {s} ({s})\n", .{ r.path, r.verdict.bucket.label(), r.verdict.reason, operation });
        } else {
            try out.print("{s}: {s}: {s}\n", .{ r.path, r.verdict.bucket.label(), r.verdict.reason });
        }
    }
    try out.print("\n{d} parts\n", .{results.len});
    for (std.enums.values(Bucket)) |bucket| {
        try out.print("{s}: {d}\n", .{ bucket.label(), counts.get(bucket) });
        if (bucket == .made) continue;
        // Each reason in the bucket, counted, in the order first met
        var reasons: std.StringArrayHashMapUnmanaged(usize) = .empty;
        defer reasons.deinit(allocator);
        for (results) |r| {
            if (r.verdict.bucket != bucket) continue;
            const entry = try reasons.getOrPut(allocator, r.verdict.reason);
            if (!entry.found_existing) entry.value_ptr.* = 0;
            entry.value_ptr.* += 1;
        }
        for (reasons.keys(), reasons.values()) |reason, n| try out.print("  {s}: {d}\n", .{ reason, n });
        if (bucket == .other) try writeOwners(out, results);
    }
}

/// The `other` bucket's parts that are known (KNOWN_OTHER), each with its note, then the
/// count of those that are not: an unowned failure to triage.
fn writeOwners(out: *std.Io.Writer, results: []const Result) !void {
    var unowned: usize = 0;
    for (results) |r| {
        if (r.verdict.bucket != .other) continue;
        if (knownNote(r.path)) |note| {
            try out.print("  known: {s}: {s}\n", .{ r.path, note });
        } else unowned += 1;
    }
    try out.print("  unowned: {d}\n", .{unowned});
}

/// The note of a part known to land in `other`, if it is one.
fn knownNote(path: []const u8) ?[]const u8 {
    for (KNOWN_OTHER) |known| {
        if (std.mem.eql(u8, known.path, path)) return known.note;
    }
    return null;
}
