const std = @import("std");
const testing = std.testing;
const ast = @import("ast.zig");
const token_span = @import("token_span.zig");
const Document = @import("../frontend/document.zig").Document;

test "token span: the spans worked out in one walk are each node's own first and last" {
    const source =
        \\class Bracket < Part
        \\  def initialize(size, holes: [3, [4, 5]])
        \\    @plate = cube(size, size / 2, 2).translate(0, 0, -1) - holes.map { |d| cylinder(2, d / 2) }.sum
        \\  end
        \\
        \\  private def label(n) = "M#{n} #{[n, { deep: [n * 2] }].inspect}"
        \\end
        \\
        \\parts = [1, 2].map do |i|
        \\  if i > 1 then Bracket.new(i * 10) else nil end
        \\end
        \\x = parts[0] ? parts[-1] : (begin; 1; rescue => e; 2; end)
        \\
    ;
    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();
    try testing.expectEqual(0, doc.diagnostics.len);
    var spans: token_span.Spans = try .init(testing.allocator, &doc.tree, doc.tree.root);
    defer spans.deinit(testing.allocator);

    // Every node the walk reaches from the root: all of them, in a parsed file
    var reached: usize = 0;
    for (0..doc.tree.nodes.items.len) |i| {
        const node: ast.NodeIndex = @fromBackingInt(@intCast(i));
        errdefer std.debug.print("node {d}: {s}\n", .{ i, @tagName(doc.tree.getNode(node).?.tag) });
        if (spans.firsts[i] == std.math.maxInt(u32)) continue;
        reached += 1;
        try testing.expectEqual(token_span.first(&doc.tree, node), spans.first(node));
        try testing.expectEqual(token_span.last(&doc.tree, node), spans.last(node));
    }
    try testing.expect(reached > 60);
    try testing.expectEqual(token_span.first(&doc.tree, .none), spans.first(.none));
    try testing.expectEqual(token_span.last(&doc.tree, .none), spans.last(.none));
}
