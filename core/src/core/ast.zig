//! The syntax tree the parser builds: a `Tree` of 8-byte `Node`s whose payloads live in flat
//! side arrays (`extra_data`, interned strings, numbers, typed spans), read back as typed
//! structs by accessors such as `Tree.methodCall`. `Builder` creates the nodes and interns
//! their strings.

const std = @import("std");
const string_escape = @import("string_escape.zig");
pub const Location = @import("token.zig").Location;

// --- AST Builder ---
/// Longest number literal accepted (underscores excluded): longer ones are errors, not
/// silently cut short.
pub const MAX_NUMBER_LITERAL_LEN = 128;

pub const UnaryOp = enum {
    negate, // -
    positive, // +
    not, // !
    bitwise_not, // ~
};

pub const BinaryOp = enum {
    add,
    subtract,
    multiply,
    divide,
    modulo,
    exponent,
    equal,
    not_equal,
    less,
    less_equal,
    greater,
    greater_equal,
    spaceship,
    logical_and,
    logical_or,
    shift_left,
    shift_right,
    /// `&`, a CSG intersection of shapes
    bitwise_and,
    bitwise_or,
    bitwise_xor,

    /// How the operator is written, as the formatter prints it and an error names it.
    pub fn symbol(self: BinaryOp) []const u8 {
        return switch (self) {
            .add => "+",
            .subtract => "-",
            .multiply => "*",
            .divide => "/",
            .modulo => "%",
            .exponent => "**",
            .equal => "==",
            .not_equal => "!=",
            .less => "<",
            .less_equal => "<=",
            .greater => ">",
            .greater_equal => ">=",
            .spaceship => "<=>",
            .logical_and => "&&",
            .logical_or => "||",
            .shift_left => "<<",
            .shift_right => ">>",
            .bitwise_and => "&",
            .bitwise_or => "|",
            .bitwise_xor => "^",
        };
    }
};

pub const ArgModifier = enum { splat, double_splat, block };
pub const NodeIndex = enum(u32) { none = std.math.maxInt(u32), _ };
pub const StringId = enum(u32) { none = std.math.maxInt(u32), _ };

/// Defines a slice of elements stored in one of the Tree's contiguous arrays
pub const Span = struct {
    start: u32,
    end: u32,

    pub const empty: Span = .{ .start = 0, .end = 0 };

    pub fn isEmpty(self: Span) bool {
        return self.start == self.end;
    }
};

/// A memory-efficient slice pointing to the contiguous string_bytes buffer
pub const StringSpan = struct {
    offset: u32,
    length: u32,
};

// --- Node Tag ---
pub const Tag = enum(u8) {
    invalid,
    number,
    string,
    boolean,
    identifier,
    symbol,
    nil,
    self_expr,
    assignment,
    multiple_assignment,
    property_assignment,
    index_assignment,
    binary_op,
    unary_op,
    ternary_op,
    method_call,
    super_call,
    lambda_expr,
    import_stmt,
    export_stmt,
    if_stmt,
    while_stmt,
    for_stmt,
    case_stmt,
    def_stmt,
    class_stmt,
    module_stmt,
    singleton_class,
    begin_stmt,
    return_stmt,
    break_stmt,
    next_stmt,
    block,
    range,
    array_literal,
    hash_literal,
    namespace_access,
    index_access,
    splat_expr,
    double_splat_expr,
    rescue_modifier,
    interpolated_string,
    /// `:"part_#{i}"`: the Symbol named by the string its parts make, laid out as
    /// `interpolated_string`'s.
    interpolated_symbol,
};

// --- Thin Node (8 bytes) ---
pub const Node = packed struct {
    tag: Tag, // 1 byte (up to 256 tags)
    main_token: u24, // 3 bytes (Index into the SoA TokenList)
    data: u32, // 4 bytes (Index into the extra_data arrays)
};

// --- Node Payloads (Reconstructed from extra_data) ---
/// A parameter of a def, a lambda or a block.
pub const Param = struct {
    name: StringId,
    default_value: NodeIndex = .none,
    modifier: ?ArgModifier = null, // For *args, **kwargs, &block
    is_keyword: bool = false,
    /// The token of its name, or of the `(` of a destructured one: where findings point.
    name_token: u32 = 0,
    /// A block's parameter in parentheses, `|(x, *rest), z|`, which takes an array apart: the
    /// parameters its elements go to, in order (Span of Param: a name, a `*` one, or another
    /// in parentheses), its own name being none. Empty for any other parameter.
    pattern: Span = .empty,
};

pub const NamedArg = struct {
    name: StringId,
    value: NodeIndex,
    modifier: ?ArgModifier = null,
};

pub const HashEntry = struct {
    key: NodeIndex,
    value: NodeIndex,
};

pub const WhenBranch = struct {
    conditions: Span, // Span of NodeIndex
    body: NodeIndex,
};

pub const LhsExpr = struct {
    name: StringId,
    modifier: ?ArgModifier = null,
};

pub const RescueClause = struct {
    errors: Span, // Span of StringId
    variable: StringId = .none,
    body: NodeIndex,
};

pub const Range = struct {
    start: NodeIndex,
    end: NodeIndex,
    step: NodeIndex = .none,
    is_exclusive: bool = false,
};

pub const Assignment = struct {
    name: StringId,
    op: ?BinaryOp = null,
    value: NodeIndex,
};

/// `a, b = 1, 2`: several names take `=` alone, so there is no operator to hold.
pub const MultipleAssignment = struct {
    lhs: Span, // Span of LhsExpr
    value: NodeIndex,
};

pub const PropertyAssignment = struct {
    target: NodeIndex,
    property: StringId,
    op: ?BinaryOp = null,
    value: NodeIndex,
};

pub const IndexAssignment = struct {
    target: NodeIndex,
    index: NodeIndex,
    op: ?BinaryOp = null,
    value: NodeIndex,
};

pub const BinaryExpr = struct {
    op: BinaryOp,
    left: NodeIndex,
    right: NodeIndex,
};

pub const UnaryExpr = struct {
    op: UnaryOp,
    operand: NodeIndex,
};

pub const TernaryExpr = struct {
    condition: NodeIndex,
    then_branch: NodeIndex,
    else_branch: NodeIndex,
};

pub const MethodCall = struct {
    receiver: NodeIndex = .none,
    method_name: StringId,
    args: Span, // Span of NamedArg
    block: NodeIndex = .none,
    is_safe: bool = false,
    end_token: u32 = 0,
    /// The token of the method's name: after the `.` for a call on a receiver (whose main
    /// token is the receiver's), so the formatter can tell where the author broke a chain.
    name_token: u32 = 0,
};

pub const SuperCall = struct {
    args: Span, // Span of NamedArg
    block: NodeIndex = .none,
    implicit_args: bool = false,
};

pub const LambdaExpr = struct {
    params: Span, // Span of Param
    body: NodeIndex,
};

pub const AliasPair = struct {
    original: StringId,
    alias: StringId,
};

pub const ImportStmt = struct {
    symbols: Span, // Span of AliasPair
    /// Never `.none`: the parser refuses an import with no path or an empty one.
    path: StringId,
    attributes: NodeIndex = .none,
    /// The names are in braces (`import { a } from`), not bare (`import a from`): for a
    /// file, braces take keys of its value, a bare name the value itself.
    braced: bool = false,
};

pub const ExportStmt = struct {
    symbols: Span, // Span of AliasPair
    /// `.none` for an export of this file's own names (no `from`); the parser refuses an
    /// empty path, which would intern to the same id.
    path: StringId,
    attributes: NodeIndex = .none,
    /// As ImportStmt's.
    braced: bool = false,
};

pub const IfStmt = struct {
    condition: NodeIndex,
    then_branch: NodeIndex,
    else_branch: NodeIndex = .none,
    is_unless: bool = false,
    end_token: u32 = 0,
};

pub const WhileStmt = struct {
    condition: NodeIndex,
    body: NodeIndex,
    is_until: bool = false,
};

/// `for a, *rest in iterable ... end`: each element of `iterable` is assigned to `targets`
/// as a multiple assignment would (one target takes the element whole).
pub const ForStmt = struct {
    targets: Span, // Span of LhsExpr
    iterable: NodeIndex,
    body: NodeIndex,
};

pub const CaseStmt = struct {
    condition: NodeIndex = .none,
    when_branches: Span, // Span of WhenBranch
    else_branch: NodeIndex = .none,
};

pub const DefStmt = struct {
    name: StringId,
    params: Span, // Span of Param
    body: NodeIndex,
    is_class_method: bool = false,
    end_token: u32 = 0,
    is_private: bool = false,
};

pub const ClassStmt = struct {
    name: NodeIndex,
    super_class: NodeIndex = .none,
    body: NodeIndex,
    end_token: u32 = 0,
};

pub const ModuleStmt = struct {
    name: StringId,
    body: NodeIndex,
    end_token: u32 = 0,
};

pub const BeginStmt = struct {
    body: NodeIndex,
    rescues: Span, // Span of RescueClause
    ensure_body: NodeIndex = .none,
};

pub const Block = struct {
    params: Span, // Span of Param, a call's block's
    stmts: Span, // Span of NodeIndex
    end_token: u32 = 0,
};

pub const ArrayLiteral = struct {
    span: Span, // Span of NodeIndex
    end_token: u32 = 0,
};

pub const IndexAccess = struct {
    target: NodeIndex,
    index: NodeIndex,
};

pub const RescueModifier = struct {
    expr: NodeIndex,
    rescue_expr: NodeIndex,
};

pub const SingletonClass = struct {
    target: NodeIndex,
    body: NodeIndex,
};

// --- Tree Structure ---
pub const Tree = struct {
    root: NodeIndex = .none,

    // Core node storage
    nodes: std.ArrayList(Node) = .empty,

    // Unified DoD Storage for all AST Payloads
    extra_data: std.ArrayList(u32) = .empty,

    // Contiguous String Interner Pool
    string_bytes: std.ArrayList(u8) = .empty,
    string_spans: std.ArrayList(StringSpan) = .empty,

    // Specific typed pools for precision arrays
    numbers: std.ArrayList(f64) = .empty,

    // Auxiliary typed lists for spans
    extra_node_indices: std.ArrayList(NodeIndex) = .empty,
    extra_string_indices: std.ArrayList(StringId) = .empty,
    named_args: std.ArrayList(NamedArg) = .empty,
    params: std.ArrayList(Param) = .empty,
    hash_entries: std.ArrayList(HashEntry) = .empty,
    when_branches: std.ArrayList(WhenBranch) = .empty,
    lhs_exprs: std.ArrayList(LhsExpr) = .empty,
    rescue_clauses: std.ArrayList(RescueClause) = .empty,
    alias_pairs: std.ArrayList(AliasPair) = .empty,

    /// The expressions written in parentheses, `(a + b)`. Nothing else is kept about
    /// grouping (the nodes say what it means); the formatter uses this to print the
    /// parentheses the author wrote.
    grouped: std.AutoHashMapUnmanaged(NodeIndex, void) = .empty,

    pub fn deinit(self: *Tree, allocator: std.mem.Allocator) void {
        self.nodes.deinit(allocator);
        self.extra_data.deinit(allocator);

        self.string_bytes.deinit(allocator);
        self.string_spans.deinit(allocator);

        self.numbers.deinit(allocator);
        self.extra_node_indices.deinit(allocator);
        self.extra_string_indices.deinit(allocator);
        self.named_args.deinit(allocator);
        self.params.deinit(allocator);
        self.hash_entries.deinit(allocator);
        self.when_branches.deinit(allocator);
        self.lhs_exprs.deinit(allocator);
        self.rescue_clauses.deinit(allocator);
        self.alias_pairs.deinit(allocator);
        self.grouped.deinit(allocator);
    }

    pub fn isGrouped(self: *const Tree, idx: NodeIndex) bool {
        return self.grouped.contains(idx);
    }

    /// Safely extracts the StringId payload from a node
    pub inline fn stringId(self: *const Tree, node: *const Node) StringId {
        _ = self;
        return @as(StringId, @fromBackingInt(node.data));
    }

    /// The text a node of a name or a literal holds (an identifier's, a String's, a
    /// Symbol's): its `stringId`'s.
    pub fn nodeString(self: *const Tree, node: *const Node) []const u8 {
        return self.getString(self.stringId(node));
    }

    // --- Accessor Helpers ---
    pub fn getNode(self: *const Tree, index: NodeIndex) ?*const Node {
        if (index == .none) return null;
        return &self.nodes.items[@backingInt(index)];
    }

    pub fn getString(self: *const Tree, id: StringId) []const u8 {
        if (id == .none) return "";
        const span = self.string_spans.items[@backingInt(id)];
        return self.string_bytes.items[span.offset .. span.offset + span.length];
    }

    pub fn getNodes(self: *const Tree, span: Span) []const NodeIndex {
        return self.extra_node_indices.items[span.start..span.end];
    }

    pub fn getAliasPairs(self: *const Tree, span: Span) []const AliasPair {
        return self.alias_pairs.items[span.start..span.end];
    }

    pub fn getStringLists(self: *const Tree, span: Span) []const StringId {
        return self.extra_string_indices.items[span.start..span.end];
    }

    pub fn getNamedArgs(self: *const Tree, span: Span) []const NamedArg {
        return self.named_args.items[span.start..span.end];
    }

    pub fn getParams(self: *const Tree, span: Span) []const Param {
        return self.params.items[span.start..span.end];
    }

    pub fn getHashEntries(self: *const Tree, span: Span) []const HashEntry {
        return self.hash_entries.items[span.start..span.end];
    }

    pub fn getWhenBranches(self: *const Tree, span: Span) []const WhenBranch {
        return self.when_branches.items[span.start..span.end];
    }

    pub fn getLhsExprs(self: *const Tree, span: Span) []const LhsExpr {
        return self.lhs_exprs.items[span.start..span.end];
    }

    pub fn getRescueClauses(self: *const Tree, span: Span) []const RescueClause {
        return self.rescue_clauses.items[span.start..span.end];
    }

    // --- Dynamic Payload Reconstructors ---

    pub fn number(self: *const Tree, node: *const Node) f64 {
        return self.numbers.items[node.data];
    }

    pub fn boolean(self: *const Tree, node: *const Node) bool {
        _ = self;
        return node.data != 0;
    }

    pub fn nodeIndex(self: *const Tree, node: *const Node) NodeIndex {
        _ = self;
        return @fromBackingInt(node.data);
    }

    pub fn nodeSpan(self: *const Tree, node: *const Node) Span {
        const base = node.data;
        return .{
            .start = self.extra_data.items[base],
            .end = self.extra_data.items[base + 1],
        };
    }

    pub fn singletonClassPayload(self: *const Tree, node: *const Node) SingletonClass {
        const base = node.data;
        return .{
            .target = @fromBackingInt(self.extra_data.items[base]),
            .body = @fromBackingInt(self.extra_data.items[base + 1]),
        };
    }

    pub fn assignment(self: *const Tree, node: *const Node) Assignment {
        const base = node.data;
        const op_val = self.extra_data.items[base + 1];
        return .{
            .name = @fromBackingInt(self.extra_data.items[base]),
            .op = if (op_val == std.math.maxInt(u32)) null else @fromBackingInt(@as(u5, @intCast(op_val))),
            .value = @fromBackingInt(self.extra_data.items[base + 2]),
        };
    }

    pub fn multipleAssignment(self: *const Tree, node: *const Node) MultipleAssignment {
        const base = node.data;
        return .{
            .lhs = .{ .start = self.extra_data.items[base], .end = self.extra_data.items[base + 1] },
            .value = @fromBackingInt(self.extra_data.items[base + 2]),
        };
    }

    pub fn propertyAssignment(self: *const Tree, node: *const Node) PropertyAssignment {
        const base = node.data;
        const op_val = self.extra_data.items[base + 2];
        return .{
            .target = @fromBackingInt(self.extra_data.items[base]),
            .property = @fromBackingInt(self.extra_data.items[base + 1]),
            .op = if (op_val == std.math.maxInt(u32)) null else @fromBackingInt(@as(u5, @intCast(op_val))),
            .value = @fromBackingInt(self.extra_data.items[base + 3]),
        };
    }

    pub fn indexAssignment(self: *const Tree, node: *const Node) IndexAssignment {
        const base = node.data;
        const op_val = self.extra_data.items[base + 2];
        return .{
            .target = @fromBackingInt(self.extra_data.items[base]),
            .index = @fromBackingInt(self.extra_data.items[base + 1]),
            .op = if (op_val == std.math.maxInt(u32)) null else @fromBackingInt(@as(u5, @intCast(op_val))),
            .value = @fromBackingInt(self.extra_data.items[base + 3]),
        };
    }

    pub fn binaryExpr(self: *const Tree, node: *const Node) BinaryExpr {
        const base = node.data;
        return .{
            .op = @fromBackingInt(@as(u5, @intCast(self.extra_data.items[base]))),
            .left = @fromBackingInt(self.extra_data.items[base + 1]),
            .right = @fromBackingInt(self.extra_data.items[base + 2]),
        };
    }

    pub fn unaryExpr(self: *const Tree, node: *const Node) UnaryExpr {
        const base = node.data;
        return .{
            .op = @fromBackingInt(@as(u2, @intCast(self.extra_data.items[base]))),
            .operand = @fromBackingInt(self.extra_data.items[base + 1]),
        };
    }

    pub fn ternaryExpr(self: *const Tree, node: *const Node) TernaryExpr {
        const base = node.data;
        return .{
            .condition = @fromBackingInt(self.extra_data.items[base]),
            .then_branch = @fromBackingInt(self.extra_data.items[base + 1]),
            .else_branch = @fromBackingInt(self.extra_data.items[base + 2]),
        };
    }

    pub fn methodCall(self: *const Tree, node: *const Node) MethodCall {
        const base = node.data;
        return .{
            .receiver = @fromBackingInt(self.extra_data.items[base]),
            .method_name = @fromBackingInt(self.extra_data.items[base + 1]),
            .args = .{ .start = self.extra_data.items[base + 2], .end = self.extra_data.items[base + 3] },
            .block = @fromBackingInt(self.extra_data.items[base + 4]),
            .is_safe = self.extra_data.items[base + 5] != 0,
            .end_token = self.extra_data.items[base + 6],
            .name_token = self.extra_data.items[base + 7],
        };
    }

    pub fn superCall(self: *const Tree, node: *const Node) SuperCall {
        const base = node.data;
        return .{
            .args = .{ .start = self.extra_data.items[base], .end = self.extra_data.items[base + 1] },
            .block = @fromBackingInt(self.extra_data.items[base + 2]),
            .implicit_args = self.extra_data.items[base + 3] != 0,
        };
    }

    pub fn lambdaExpr(self: *const Tree, node: *const Node) LambdaExpr {
        const base = node.data;
        return .{
            .params = .{ .start = self.extra_data.items[base], .end = self.extra_data.items[base + 1] },
            .body = @fromBackingInt(self.extra_data.items[base + 2]),
        };
    }

    pub fn importStmt(self: *const Tree, node: *const Node) ImportStmt {
        const base = node.data;
        return .{
            .symbols = .{ .start = self.extra_data.items[base], .end = self.extra_data.items[base + 1] },
            .path = @fromBackingInt(self.extra_data.items[base + 2]),
            .attributes = @fromBackingInt(self.extra_data.items[base + 3]),
            .braced = self.extra_data.items[base + 4] != 0,
        };
    }

    pub fn exportStmt(self: *const Tree, node: *const Node) ExportStmt {
        const base = node.data;
        return .{
            .symbols = .{ .start = self.extra_data.items[base], .end = self.extra_data.items[base + 1] },
            .path = @fromBackingInt(self.extra_data.items[base + 2]),
            .attributes = @fromBackingInt(self.extra_data.items[base + 3]),
            .braced = self.extra_data.items[base + 4] != 0,
        };
    }

    pub fn ifStmt(self: *const Tree, node: *const Node) IfStmt {
        const base = node.data;
        return .{
            .condition = @fromBackingInt(self.extra_data.items[base]),
            .then_branch = @fromBackingInt(self.extra_data.items[base + 1]),
            .else_branch = @fromBackingInt(self.extra_data.items[base + 2]),
            .is_unless = self.extra_data.items[base + 3] != 0,
            .end_token = self.extra_data.items[base + 4],
        };
    }

    pub fn whileStmt(self: *const Tree, node: *const Node) WhileStmt {
        const base = node.data;
        return .{
            .condition = @fromBackingInt(self.extra_data.items[base]),
            .body = @fromBackingInt(self.extra_data.items[base + 1]),
            .is_until = self.extra_data.items[base + 2] != 0,
        };
    }

    pub fn forStmt(self: *const Tree, node: *const Node) ForStmt {
        const base = node.data;
        return .{
            .targets = .{ .start = self.extra_data.items[base], .end = self.extra_data.items[base + 1] },
            .iterable = @fromBackingInt(self.extra_data.items[base + 2]),
            .body = @fromBackingInt(self.extra_data.items[base + 3]),
        };
    }

    pub fn caseStmt(self: *const Tree, node: *const Node) CaseStmt {
        const base = node.data;
        return .{
            .condition = @fromBackingInt(self.extra_data.items[base]),
            .when_branches = .{ .start = self.extra_data.items[base + 1], .end = self.extra_data.items[base + 2] },
            .else_branch = @fromBackingInt(self.extra_data.items[base + 3]),
        };
    }

    pub fn defStmt(self: *const Tree, node: *const Node) DefStmt {
        const base = node.data;
        return .{
            .name = @fromBackingInt(self.extra_data.items[base]),
            .params = .{ .start = self.extra_data.items[base + 1], .end = self.extra_data.items[base + 2] },
            .body = @fromBackingInt(self.extra_data.items[base + 3]),
            .is_class_method = self.extra_data.items[base + 4] != 0,
            .end_token = self.extra_data.items[base + 5],
            .is_private = self.extra_data.items[base + 6] != 0,
        };
    }

    pub fn classStmt(self: *const Tree, node: *const Node) ClassStmt {
        const base = node.data;
        return .{
            .name = @fromBackingInt(self.extra_data.items[base]),
            .super_class = @fromBackingInt(self.extra_data.items[base + 1]),
            .body = @fromBackingInt(self.extra_data.items[base + 2]),
            .end_token = self.extra_data.items[base + 3],
        };
    }

    /// The name a class statement gives its class: `Nut`, in `class Nut` and in
    /// `class Fasteners::Nut` (whose name node is a path, no identifier's string).
    pub fn className(self: *const Tree, cs: ClassStmt) StringId {
        const name_node = self.getNode(cs.name).?;
        if (name_node.tag != .namespace_access) return self.stringId(name_node);
        const path = self.getStringLists(self.nodeSpan(name_node));
        return path[path.len - 1];
    }

    /// The namespace a class statement's path puts its class in, outermost first:
    /// `Fasteners` in `class Fasteners::Nut`; none for a plain name.
    pub fn classNamespace(self: *const Tree, cs: ClassStmt) []const StringId {
        const name_node = self.getNode(cs.name).?;
        if (name_node.tag != .namespace_access) return &.{};
        const path = self.getStringLists(self.nodeSpan(name_node));
        return path[0 .. path.len - 1];
    }

    pub fn moduleStmt(self: *const Tree, node: *const Node) ModuleStmt {
        const base = node.data;
        return .{
            .name = @fromBackingInt(self.extra_data.items[base]),
            .body = @fromBackingInt(self.extra_data.items[base + 1]),
            .end_token = self.extra_data.items[base + 2],
        };
    }

    pub fn beginStmt(self: *const Tree, node: *const Node) BeginStmt {
        const base = node.data;
        return .{
            .body = @fromBackingInt(self.extra_data.items[base]),
            .rescues = .{ .start = self.extra_data.items[base + 1], .end = self.extra_data.items[base + 2] },
            .ensure_body = @fromBackingInt(self.extra_data.items[base + 3]),
        };
    }

    pub fn block(self: *const Tree, node: *const Node) Block {
        const base = node.data;
        return .{
            .params = .{ .start = self.extra_data.items[base], .end = self.extra_data.items[base + 1] },
            .stmts = .{ .start = self.extra_data.items[base + 2], .end = self.extra_data.items[base + 3] },
            .end_token = self.extra_data.items[base + 4],
        };
    }

    /// The `}` that closes a hash literal (its entries are `nodeSpan`).
    pub fn hashEndToken(self: *const Tree, node: *const Node) u32 {
        return self.extra_data.items[node.data + 2];
    }

    pub fn arrayLiteral(self: *const Tree, node: *const Node) ArrayLiteral {
        const base = node.data;
        return .{
            .span = .{ .start = self.extra_data.items[base], .end = self.extra_data.items[base + 1] },
            .end_token = self.extra_data.items[base + 2],
        };
    }

    pub fn range(self: *const Tree, node: *const Node) Range {
        const base = node.data;
        return .{
            .start = @fromBackingInt(self.extra_data.items[base]),
            .end = @fromBackingInt(self.extra_data.items[base + 1]),
            .step = @fromBackingInt(self.extra_data.items[base + 2]),
            .is_exclusive = self.extra_data.items[base + 3] != 0,
        };
    }

    pub fn indexAccess(self: *const Tree, node: *const Node) IndexAccess {
        const base = node.data;
        return .{
            .target = @fromBackingInt(self.extra_data.items[base]),
            .index = @fromBackingInt(self.extra_data.items[base + 1]),
        };
    }

    pub fn rescueModifier(self: *const Tree, node: *const Node) RescueModifier {
        const base = node.data;
        return .{
            .expr = @fromBackingInt(self.extra_data.items[base]),
            .rescue_expr = @fromBackingInt(self.extra_data.items[base + 1]),
        };
    }
};

/// The value of a number literal (`1_000`, `2.5e3`, `0xff`, `0b101`, `0o17`), or null when
/// it is malformed, too long, or out of range (an integer beyond i64, or a value beyond
/// ±1.8e308). Each used to become 0 or Infinity silently.
pub fn parseNumberLiteral(lexeme: []const u8) ?f64 {
    var buf: [MAX_NUMBER_LITERAL_LEN]u8 = undefined;
    var len: usize = 0;
    for (lexeme) |c| {
        if (c == '_') continue;
        if (len == buf.len) return null;
        buf[len] = c;
        len += 1;
    }
    const digits = buf[0..len];

    const radix: ?u8 = if (digits.len > 2 and digits[0] == '0') switch (digits[1]) {
        'x', 'X' => 16,
        'b', 'B' => 2,
        'o', 'O' => 8,
        else => null,
    } else null;
    const val: f64 = if (radix) |r|
        @floatFromInt(std.fmt.parseInt(i64, digits[2..], r) catch return null)
    else
        std.fmt.parseFloat(f64, digits) catch return null;
    return if (std.math.isFinite(val)) val else null;
}

pub const Builder = struct {
    allocator: std.mem.Allocator,
    tree: Tree,
    number_map: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    intern_map: std.HashMapUnmanaged(StringId, void, InternContext, std.hash_map.default_max_load_percentage) = .empty,

    // The Map Context (Used when the hash map resizes and moves StringIds around)
    const InternContext = struct {
        tree: *const Tree,

        pub fn hash(self: InternContext, key: StringId) u64 {
            return std.hash_map.hashString(self.tree.getString(key));
        }

        pub fn eql(self: InternContext, a: StringId, b: StringId) bool {
            return std.mem.eql(u8, self.tree.getString(a), self.tree.getString(b));
        }
    };

    // The Adapter Context (Used when looking up a raw []const u8 slice against stored StringIds)
    const StringAdapter = struct {
        tree: *const Tree,

        pub fn hash(self: StringAdapter, adapted_key: []const u8) u64 {
            _ = self;
            return std.hash_map.hashString(adapted_key);
        }

        pub fn eql(self: StringAdapter, adapted_key: []const u8, key: StringId) bool {
            return std.mem.eql(u8, adapted_key, self.tree.getString(key));
        }
    };

    pub fn init(allocator: std.mem.Allocator) Builder {
        return .{
            .allocator = allocator,
            .tree = .{},
        };
    }

    pub fn deinit(self: *Builder) void {
        self.number_map.deinit(self.allocator);
        self.intern_map.deinit(self.allocator);
        self.tree.deinit(self.allocator);
    }

    /// Pre-allocates memory for the AST to prevent dynamic resizing during parsing.
    pub fn ensureTotalCapacity(self: *Builder, allocator: std.mem.Allocator, node_capacity: usize) !void {
        try self.tree.nodes.ensureTotalCapacity(allocator, node_capacity);
        try self.tree.extra_data.ensureTotalCapacity(allocator, node_capacity * 2);
        try self.tree.string_bytes.ensureTotalCapacity(allocator, node_capacity * 8);
        try self.tree.string_spans.ensureTotalCapacity(allocator, node_capacity);
        // Pre-allocate the number map. (We assume ~1/4 of nodes are numbers)
        try self.number_map.ensureTotalCapacity(allocator, @intCast(node_capacity / 4));
    }

    /// Core allocation method for the 8-byte Tiny Node
    pub fn createNode(self: *Builder, tag: Tag, main_token: u24, data: u32) !NodeIndex {
        const index: u32 = @intCast(self.tree.nodes.items.len);
        try self.tree.nodes.append(self.allocator, .{
            .tag = tag,
            .main_token = main_token,
            .data = data,
        });
        return @as(NodeIndex, @fromBackingInt(index));
    }

    pub fn intern(self: *Builder, str: []const u8) !StringId {
        if (str.len == 0) return .none;

        const map_ctx = InternContext{ .tree = &self.tree };
        const adapter = StringAdapter{ .tree = &self.tree };

        const gop = try self.intern_map.getOrPutContextAdapted(self.allocator, str, adapter, map_ctx);
        if (gop.found_existing) {
            return gop.key_ptr.*;
        }

        const offset: u32 = @intCast(self.tree.string_bytes.items.len);
        try self.tree.string_bytes.appendSlice(self.allocator, str);
        const id: StringId = @fromBackingInt(@as(u32, @intCast(self.tree.string_spans.items.len)));
        try self.tree.string_spans.append(self.allocator, .{
            .offset = offset,
            .length = @intCast(str.len),
        });
        gop.key_ptr.* = id;
        return id;
    }

    /// Interns `input` with its escape sequences (\n, \", \u{...}) decoded; an invalid one
    /// fails with error.InvalidEscape, described in `problem` (string_escape.zig).
    pub fn internUnescaped(self: *Builder, input: []const u8, problem: *string_escape.Problem) string_escape.Error!StringId {
        // Fast path: if no backslashes exist, intern directly
        if (std.mem.findScalar(u8, input, '\\') == null) {
            return try self.intern(input);
        }

        var buf = try std.ArrayList(u8).initCapacity(self.allocator, input.len);
        defer buf.deinit(self.allocator);
        try string_escape.unescapeInto(&buf, self.allocator, input, problem);
        return try self.intern(buf.items);
    }

    /// Serializes payloads sequentially into the global DoD extra_data array
    fn addExtra(self: *Builder, items: anytype) !u32 {
        const start: u32 = @intCast(self.tree.extra_data.items.len);
        inline for (items) |item| {
            const T = @TypeOf(item);
            if (T == u32) {
                try self.tree.extra_data.append(self.allocator, item);
            } else if (T == bool) {
                try self.tree.extra_data.append(self.allocator, if (item) 1 else 0);
            } else if (T == Span) {
                try self.tree.extra_data.append(self.allocator, item.start);
                try self.tree.extra_data.append(self.allocator, item.end);
            } else if (@typeInfo(T) == .optional) {
                if (item) |v| {
                    try self.tree.extra_data.append(self.allocator, @backingInt(v));
                } else {
                    try self.tree.extra_data.append(self.allocator, std.math.maxInt(u32));
                }
            } else if (@typeInfo(T) == .@"enum") {
                try self.tree.extra_data.append(self.allocator, @backingInt(item));
            } else {
                @compileError("Unsupported type for addExtra: " ++ @typeName(T));
            }
        }
        return start;
    }

    // --- Span Generators (Side-Table Arrays) ---

    pub fn addNodes(self: *Builder, items: []const NodeIndex) !Span {
        const start: u32 = @intCast(self.tree.extra_node_indices.items.len);
        try self.tree.extra_node_indices.appendSlice(self.allocator, items);
        return Span{ .start = start, .end = start + @as(u32, @intCast(items.len)) };
    }

    pub fn addAliasPairs(self: *Builder, items: []const AliasPair) !Span {
        const start: u32 = @intCast(self.tree.alias_pairs.items.len);
        try self.tree.alias_pairs.appendSlice(self.allocator, items);
        return Span{ .start = start, .end = start + @as(u32, @intCast(items.len)) };
    }

    pub fn addStringLists(self: *Builder, items: []const StringId) !Span {
        const start: u32 = @intCast(self.tree.extra_string_indices.items.len);
        try self.tree.extra_string_indices.appendSlice(self.allocator, items);
        return Span{ .start = start, .end = start + @as(u32, @intCast(items.len)) };
    }

    pub fn addNamedArgs(self: *Builder, items: []const NamedArg) !Span {
        const start: u32 = @intCast(self.tree.named_args.items.len);
        try self.tree.named_args.appendSlice(self.allocator, items);
        return Span{ .start = start, .end = start + @as(u32, @intCast(items.len)) };
    }

    pub fn addParams(self: *Builder, items: []const Param) !Span {
        const start: u32 = @intCast(self.tree.params.items.len);
        try self.tree.params.appendSlice(self.allocator, items);
        return Span{ .start = start, .end = start + @as(u32, @intCast(items.len)) };
    }

    pub fn addLhsExprs(self: *Builder, items: []const LhsExpr) !Span {
        const start: u32 = @intCast(self.tree.lhs_exprs.items.len);
        try self.tree.lhs_exprs.appendSlice(self.allocator, items);
        return Span{ .start = start, .end = start + @as(u32, @intCast(items.len)) };
    }

    pub fn addWhenBranches(self: *Builder, items: []const WhenBranch) !Span {
        const start: u32 = @intCast(self.tree.when_branches.items.len);
        try self.tree.when_branches.appendSlice(self.allocator, items);
        return Span{ .start = start, .end = start + @as(u32, @intCast(items.len)) };
    }

    pub fn addRescueClauses(self: *Builder, items: []const RescueClause) !Span {
        const start: u32 = @intCast(self.tree.rescue_clauses.items.len);
        try self.tree.rescue_clauses.appendSlice(self.allocator, items);
        return Span{ .start = start, .end = start + @as(u32, @intCast(items.len)) };
    }

    pub fn addHashEntries(self: *Builder, items: []const HashEntry) !Span {
        const start: u32 = @intCast(self.tree.hash_entries.items.len);
        try self.tree.hash_entries.appendSlice(self.allocator, items);
        return Span{ .start = start, .end = start + @as(u32, @intCast(items.len)) };
    }

    // --- AST Node Constructors ---

    pub fn invalidNode(self: *Builder, main_token: u24) !NodeIndex {
        return self.createNode(.invalid, main_token, 0);
    }

    pub fn number(self: *Builder, lexeme_str: []const u8, main_token: u24) !NodeIndex {
        // The parser reports a literal that doesn't parse; 0 keeps the tree well-formed.
        const val = parseNumberLiteral(lexeme_str) orelse 0.0;

        // --- Float Deduplication Logic ---
        const bits: u64 = @bitCast(val);
        const gop = try self.number_map.getOrPut(self.allocator, bits);
        if (!gop.found_existing) {
            // It's a new unique number, append it to the tree
            gop.value_ptr.* = @as(u32, @intCast(self.tree.numbers.items.len));
            try self.tree.numbers.append(self.allocator, val);
        }

        // Return the node pointing to the shared index
        return self.createNode(.number, main_token, gop.value_ptr.*);
    }

    pub fn stringNode(self: *Builder, lexeme_str: []const u8, main_token: u24) !NodeIndex {
        const str_id = try self.intern(lexeme_str);
        return self.createNode(.string, main_token, @backingInt(str_id));
    }

    /// The node of a single-quoted or `%q` literal, `tag` `.string` or `.symbol` (`:'a b'`),
    /// decoded by string_escape.unescapeRawInto, `open` its opening delimiter.
    pub fn quotedNodeRaw(self: *Builder, tag: Tag, lexeme_str: []const u8, main_token: u24, open: u8) !NodeIndex {
        var buf = try std.ArrayList(u8).initCapacity(self.allocator, lexeme_str.len);
        defer buf.deinit(self.allocator);
        try string_escape.unescapeRawInto(&buf, self.allocator, lexeme_str, open);
        const str_id = try self.intern(buf.items);
        return self.createNode(tag, main_token, @backingInt(str_id));
    }

    /// The node of a double-quoted literal, `tag` `.string` or `.symbol` (`:"a\tb"`), its
    /// escapes decoded (internUnescaped).
    pub fn quotedNode(self: *Builder, tag: Tag, lexeme_str: []const u8, main_token: u24, problem: *string_escape.Problem) string_escape.Error!NodeIndex {
        const str_id = try self.internUnescaped(lexeme_str, problem);
        return self.createNode(tag, main_token, @backingInt(str_id));
    }

    /// A bare symbol's node, `name` its token's text: the lexer gives it without the colon.
    /// A quoted symbol is a `quotedNode` (a leading colon is the name's own: `:":"` is the
    /// symbol named ":", which used to lose it and become the empty symbol).
    pub fn symbolNode(self: *Builder, name: []const u8, main_token: u24) !NodeIndex {
        const str_id = try self.intern(name);
        return self.createNode(.symbol, main_token, @backingInt(str_id));
    }

    pub fn identifierNode(self: *Builder, lexeme_str: []const u8, main_token: u24) !NodeIndex {
        const str_id = try self.intern(lexeme_str);
        return self.createNode(.identifier, main_token, @backingInt(str_id));
    }

    pub fn booleanNode(self: *Builder, val: bool, main_token: u24) !NodeIndex {
        return self.createNode(.boolean, main_token, if (val) 1 else 0);
    }

    /// Records that `idx` was written in parentheses (see Tree.grouped).
    pub fn markGrouped(self: *Builder, idx: NodeIndex) !void {
        try self.tree.grouped.put(self.allocator, idx, {});
    }

    pub fn nilNode(self: *Builder, main_token: u24) !NodeIndex {
        return self.createNode(.nil, main_token, 0);
    }

    pub fn selfExprNode(self: *Builder, main_token: u24) !NodeIndex {
        return self.createNode(.self_expr, main_token, 0);
    }

    pub fn assignment(self: *Builder, name: StringId, op: ?BinaryOp, val: NodeIndex, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ name, op, val });
        return self.createNode(.assignment, main_token, data_idx);
    }

    pub fn multipleAssignment(self: *Builder, lhs: Span, val: NodeIndex, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ lhs, val });
        return self.createNode(.multiple_assignment, main_token, data_idx);
    }

    pub fn propertyAssignment(self: *Builder, target: NodeIndex, prop: StringId, op: ?BinaryOp, val: NodeIndex, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ target, prop, op, val });
        return self.createNode(.property_assignment, main_token, data_idx);
    }

    pub fn indexAssignment(self: *Builder, target: NodeIndex, index: NodeIndex, op: ?BinaryOp, val: NodeIndex, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ target, index, op, val });
        return self.createNode(.index_assignment, main_token, data_idx);
    }

    pub fn binary(self: *Builder, op: BinaryOp, left: NodeIndex, right: NodeIndex, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ op, left, right });
        return self.createNode(.binary_op, main_token, data_idx);
    }

    pub fn unary(self: *Builder, op: UnaryOp, operand: NodeIndex, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ op, operand });
        return self.createNode(.unary_op, main_token, data_idx);
    }

    pub fn ternary(self: *Builder, cond: NodeIndex, then_b: NodeIndex, else_b: NodeIndex, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ cond, then_b, else_b });
        return self.createNode(.ternary_op, main_token, data_idx);
    }

    pub fn methodCall(self: *Builder, receiver: NodeIndex, name: StringId, args: Span, block_idx: NodeIndex, is_safe: bool, end_token: u32, main_token: u24) !NodeIndex {
        return self.methodCallAt(receiver, name, args, block_idx, is_safe, end_token, main_token, main_token);
    }

    /// `methodCall` for a call whose name isn't at its main token (`a.b`).
    pub fn methodCallAt(self: *Builder, receiver: NodeIndex, name: StringId, args: Span, block_idx: NodeIndex, is_safe: bool, end_token: u32, main_token: u24, name_token: u32) !NodeIndex {
        const data_idx = try self.addExtra(.{ receiver, name, args, block_idx, is_safe, end_token, name_token });
        return self.createNode(.method_call, main_token, data_idx);
    }

    pub fn superCall(self: *Builder, args: Span, block_idx: NodeIndex, implicit_args: bool, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ args, block_idx, implicit_args });
        return self.createNode(.super_call, main_token, data_idx);
    }

    pub fn lambdaExpr(self: *Builder, params: Span, body: NodeIndex, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ params, body });
        return self.createNode(.lambda_expr, main_token, data_idx);
    }

    pub fn importStmt(self: *Builder, symbols: Span, path: StringId, attrs: NodeIndex, braced: bool, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ symbols, path, attrs, braced });
        return self.createNode(.import_stmt, main_token, data_idx);
    }

    pub fn exportStmt(self: *Builder, symbols: Span, path: StringId, attrs: NodeIndex, braced: bool, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ symbols, path, attrs, braced });
        return self.createNode(.export_stmt, main_token, data_idx);
    }

    pub fn ifStmt(self: *Builder, cond: NodeIndex, then_b: NodeIndex, else_b: NodeIndex, is_unless: bool, end_token: u32, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ cond, then_b, else_b, is_unless, end_token });
        return self.createNode(.if_stmt, main_token, data_idx);
    }

    pub fn whileStmt(self: *Builder, cond: NodeIndex, body: NodeIndex, is_until: bool, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ cond, body, is_until });
        return self.createNode(.while_stmt, main_token, data_idx);
    }

    pub fn forStmt(self: *Builder, targets: Span, iterable: NodeIndex, body: NodeIndex, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ targets, iterable, body });
        return self.createNode(.for_stmt, main_token, data_idx);
    }

    pub fn caseStmt(self: *Builder, cond: NodeIndex, branches: Span, else_b: NodeIndex, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ cond, branches, else_b });
        return self.createNode(.case_stmt, main_token, data_idx);
    }

    pub fn defStmt(self: *Builder, name: StringId, params: Span, body: NodeIndex, is_class_method: bool, end_token: u32, is_private: bool, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ name, params, body, is_class_method, end_token, is_private });
        return self.createNode(.def_stmt, main_token, data_idx);
    }

    pub fn classStmt(self: *Builder, name: NodeIndex, super_class: NodeIndex, body: NodeIndex, end_token: u32, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ name, super_class, body, end_token });
        return self.createNode(.class_stmt, main_token, data_idx);
    }

    pub fn moduleStmt(self: *Builder, name: StringId, body: NodeIndex, end_token: u32, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ name, body, end_token });
        return self.createNode(.module_stmt, main_token, data_idx);
    }

    pub fn beginStmt(self: *Builder, body: NodeIndex, rescues: Span, ensure_body: NodeIndex, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ body, rescues, ensure_body });
        return self.createNode(.begin_stmt, main_token, data_idx);
    }

    /// A body: a program's, a branch's, or a call's block with its parameters (`params`, a
    /// Span of Param; empty for the others).
    pub fn block(self: *Builder, params: Span, stmts: []const NodeIndex, end_token: u32, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ params, try self.addNodes(stmts), end_token });
        return self.createNode(.block, main_token, data_idx);
    }

    pub fn arrayLiteral(self: *Builder, span: Span, end_token: u32, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ span, end_token });
        return self.createNode(.array_literal, main_token, data_idx);
    }

    pub fn range(self: *Builder, start: NodeIndex, end: NodeIndex, step: NodeIndex, is_excl: bool, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ start, end, step, is_excl });
        return self.createNode(.range, main_token, data_idx);
    }

    pub fn indexAccess(self: *Builder, target: NodeIndex, idx: NodeIndex, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ target, idx });
        return self.createNode(.index_access, main_token, data_idx);
    }

    pub fn rescueModifier(self: *Builder, expr: NodeIndex, rescue_expr: NodeIndex, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ expr, rescue_expr });
        return self.createNode(.rescue_modifier, main_token, data_idx);
    }

    pub fn singletonClass(self: *Builder, target: NodeIndex, body: NodeIndex, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ target, body });
        return self.createNode(.singleton_class, main_token, data_idx);
    }

    pub fn hashLiteral(self: *Builder, entries: Span, end_token: u32, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{ entries, end_token });
        return self.createNode(.hash_literal, main_token, data_idx);
    }

    pub fn namespaceAccess(self: *Builder, path: Span, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{path});
        return self.createNode(.namespace_access, main_token, data_idx);
    }

    /// An `.interpolated_string` or `.interpolated_symbol` (`tag`) of `parts`.
    pub fn interpolated(self: *Builder, tag: Tag, parts: Span, main_token: u24) !NodeIndex {
        const data_idx = try self.addExtra(.{parts});
        return self.createNode(tag, main_token, data_idx);
    }

    pub fn returnStmt(self: *Builder, val: NodeIndex, main_token: u24) !NodeIndex {
        return self.createNode(.return_stmt, main_token, @backingInt(val));
    }

    pub fn breakStmt(self: *Builder, val: NodeIndex, main_token: u24) !NodeIndex {
        return self.createNode(.break_stmt, main_token, @backingInt(val));
    }

    pub fn nextStmt(self: *Builder, val: NodeIndex, main_token: u24) !NodeIndex {
        return self.createNode(.next_stmt, main_token, @backingInt(val));
    }

    pub fn splatExpr(self: *Builder, expr: NodeIndex, main_token: u24) !NodeIndex {
        return self.createNode(.splat_expr, main_token, @backingInt(expr));
    }

    pub fn doubleSplatExpr(self: *Builder, expr: NodeIndex, main_token: u24) !NodeIndex {
        return self.createNode(.double_splat_expr, main_token, @backingInt(expr));
    }
};
