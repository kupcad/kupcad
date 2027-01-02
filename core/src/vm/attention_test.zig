const std = @import("std");
const testing = std.testing;
const Attention = @import("attention.zig").Attention;

test "Attention: a pause, an evaluation's end and the run's are asked and taken back each on its own" {
    var attention: Attention = .{};
    try testing.expect(!attention.asked());
    try testing.expect(!attention.takePause());
    try testing.expect(!attention.clearEvaluation());

    attention.pause();
    try testing.expect(attention.asked() and !attention.ending());
    try testing.expect(!attention.clearEvaluation());
    try testing.expect(attention.takePause());
    try testing.expect(!attention.takePause());

    attention.endEvaluation();
    attention.pause();
    try testing.expect(attention.ending() and !attention.endsRun());
    try testing.expect(attention.clearEvaluation());
    try testing.expect(!attention.clearEvaluation() and !attention.ending());
    try testing.expect(attention.takePause());

    attention.endRun();
    try testing.expect(attention.ending() and attention.endsRun());
    try testing.expect(!attention.clearEvaluation() and attention.endsRun());
}
