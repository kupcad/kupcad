//! `Attention`: what a run is asked to do at its next look, by its host from another thread
//! or by the VM itself, in the one word its loop reads at each turn. Zero, the usual word,
//! asks nothing.

const std = @import("std");

const END_RUN: u8 = 1;
const PAUSE: u8 = 2;
const END_EVALUATION: u8 = 4;
const END = END_RUN | END_EVALUATION;

pub const Attention = struct {
    /// Eight bits wide: wider atomics aren't all there on the wasm32 baseline.
    word: std.atomic.Value(u8) = .init(0),

    /// Whether anything is asked. Relaxed: the word publishes nothing, the run only has to
    /// see it soon.
    pub inline fn asked(self: *const Attention) bool {
        return self.word.load(.monotonic) != 0;
    }

    /// Whether what runs now is to end: the run, or the evaluation at its pause.
    pub fn ending(self: *const Attention) bool {
        return self.word.load(.acquire) & END != 0;
    }

    /// Ends the run. It stays asked: what the run is in ends one after the other.
    pub fn endRun(self: *Attention) void {
        _ = self.word.fetchOr(END_RUN, .release);
    }

    pub fn endsRun(self: *const Attention) bool {
        return self.word.load(.acquire) & END_RUN != 0;
    }

    /// A run begins: what ended the one before doesn't end it.
    pub fn beginRun(self: *Attention) void {
        _ = self.word.fetchAnd(~END, .release);
    }

    /// Ends what is evaluated at a pause, and not the run paused.
    pub fn endEvaluation(self: *Attention) void {
        _ = self.word.fetchOr(END_EVALUATION, .release);
    }

    /// An evaluation begins, or is over: what was asked of it goes with it. Whether it was
    /// asked to end.
    pub fn clearEvaluation(self: *Attention) bool {
        return self.word.fetchAnd(~END_EVALUATION, .acq_rel) & END_EVALUATION != 0;
    }

    /// Pauses the run at its next stop.
    pub fn pause(self: *Attention) void {
        _ = self.word.fetchOr(PAUSE, .release);
    }

    /// Whether a pause was asked, which is no more.
    pub fn takePause(self: *Attention) bool {
        return self.word.fetchAnd(~PAUSE, .acq_rel) & PAUSE != 0;
    }
};
