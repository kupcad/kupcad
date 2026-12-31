//! The spatial indexes' reference scan, for the index-vs-scan contract
//! (index_scan_test.zig; research/brepkit-booleans.md, idea 4): while a test sets
//! `reference`, a grid query visits every item in index order, a welder's `near` returns
//! every kept index in order, a BVH query visits every item whose box meets the query,
//! in index order, as a full scan does, and the overlay's sorted searches (`cutPass`,
//! `nearAcrossInputs`) and the paves' sweep of `sectionsApart` ask every pair, as two
//! planar faces' marks and the elements of a hull of sketches are. A test runs
//! an operation with its indexes and again with the scan, and the two must agree to the
//! bit, the order the caller picks by included: an index answers only what a scan would.
//! Outside tests it is compiled away.

const builtin = @import("builtin");

/// Set by a test, and reset before it returns; never outside tests.
pub var reference: bool = false;

/// Whether the indexes answer by the full scan now.
pub fn scanning() bool {
    return builtin.is_test and reference;
}
