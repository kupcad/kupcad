//! Finding one text in another in time linear in both, whatever they hold: `Finder`, the
//! Two-Way algorithm (Crochemore and Perrin, 1991), which needs no table. std.mem.find skips
//! by the needle's last bytes, which for a needle `aa…ab` in a text of `a`s compares the
//! whole needle at each position: `include?` of a 260,000-byte needle in 790,000 bytes took
//! half a minute inside one call, where no limit stops a script.

const std = @import("std");

/// A needle no longer than this is found by std.mem.find: its worst case is this many
/// comparisons a position, and it is the faster on the short needles scripts mostly give.
const SHORT_NEEDLE = 32;

/// A needle, ready to be found in any text, over and over.
pub const Finder = struct {
    needle: []const u8,
    /// How long the left of the two parts the needle is cut into is (it may be empty); the
    /// search compares the right part forwards, then the left backwards. Unused for a short
    /// needle.
    left: usize,
    /// How far a failed match of the left part moves on: the needle's period when it
    /// repeats with one (`periodic`), else a shift no match can be missed by.
    shift: usize,
    periodic: bool,

    /// `needle` isn't empty.
    pub fn init(needle: []const u8) Finder {
        std.debug.assert(needle.len > 0);
        if (needle.len <= SHORT_NEEDLE) return .{ .needle = needle, .left = 0, .shift = 0, .periodic = false };
        // The critical factorization: the later of the two maximal suffixes, one for each
        // order of the bytes
        const a = maximalSuffix(needle, .lt);
        const b = maximalSuffix(needle, .gt);
        const split = if (a.start > b.start) a else b;
        const left = split.start;
        const periodic = split.period + left <= needle.len and std.mem.eql(u8, needle[0..left], needle[split.period..][0..left]);
        return .{
            .needle = needle,
            .left = left,
            .shift = if (periodic) split.period else @max(left, needle.len - left) + 1,
            .periodic = periodic,
        };
    }

    /// Where the needle first occurs in `text` at or after `from`, null when nowhere.
    pub fn next(self: Finder, text: []const u8, from: usize) ?usize {
        const needle = self.needle;
        if (from > text.len or text.len - from < needle.len) return null;
        if (needle.len <= SHORT_NEEDLE) return std.mem.findPos(u8, text, from, needle);

        const last = text.len - needle.len;
        var at = from;
        // How many of the needle's first bytes are known to match at `at` (periodic only)
        var known: usize = 0;
        while (at <= last) {
            var i = @max(self.left, known);
            while (i < needle.len and needle[i] == text[at + i]) i += 1;
            if (i < needle.len) {
                at += i + 1 - self.left;
                known = 0;
                continue;
            }
            // The right part matches: the left, backwards, down to what is known
            var left = self.left;
            while (left > known and needle[left - 1] == text[at + left - 1]) left -= 1;
            if (left <= known) return at;
            at += self.shift;
            known = if (self.periodic) needle.len - self.shift else 0;
        }
        return null;
    }

    const Suffix = struct { start: usize, period: usize };

    /// The maximal suffix of `x` when bytes are ordered by `smaller` (.lt: as they are;
    /// .gt: reversed): where it starts, and its period.
    fn maximalSuffix(x: []const u8, comptime smaller: std.math.Order) Suffix {
        // Where the suffix starts, not the byte before it as the paper has it: unsigned
        var start: usize = 0;
        var j: usize = 0;
        var k: usize = 1;
        var period: usize = 1;
        while (j + k < x.len) {
            const a = x[j + k];
            const b = x[start + k - 1];
            const order = std.math.order(a, b);
            if (order == smaller) {
                j += k;
                k = 1;
                period = j + 1 - start;
            } else if (order == .eq) {
                if (k != period) {
                    k += 1;
                } else {
                    j += period;
                    k = 1;
                }
            } else {
                start = j + 1;
                j = start;
                k = 1;
                period = 1;
            }
        }
        return .{ .start = start, .period = period };
    }
};
