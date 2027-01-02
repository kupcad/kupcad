//! `Parser`: builds the AST from the lexer's tokens by recursive descent, with operator
//! precedence for expressions (`Precedence`, `binaryPrecedence`, shared with the formatter).
//! It reports an error and resynchronises at the next statement, and bounds the AST's depth.
//! Driven by document.zig (`parseProgram`).

const std = @import("std");
const lexer_mod = @import("lexer.zig");
const EarlierNames = @import("../core/earlier_names.zig").EarlierNames;
const limits = @import("../core/limits.zig");
const ast = @import("../core/ast.zig");
const common_token = @import("../core/token.zig");
const common_errors = @import("../core/errors.zig");
const string_escape = @import("../core/string_escape.zig");
const import_kind = @import("../core/import_kind.zig");
const identifier = @import("../core/identifier.zig");

const Tag = lexer_mod.Tag;
const Diagnostics = common_errors.Diagnostics;
const Code = common_errors.Code;

const RescueEnsurePayload = struct {
    rescues: ast.Span,
    ensure_body: ast.NodeIndex,
};

/// The rest parameters (`*rest`, `**opts`) and the block parameter (`&b`) a parameter list
/// has taken so far. A list takes one of each, as in Ruby: a second was accepted, and got
/// nothing.
const RestParams = struct {
    splat: bool = false,
    double_splat: bool = false,
    block: bool = false,
};

/// A token as an error names it (`Parser.tokenName`).
const TokenName = struct {
    tag: Tag,
    text: []const u8,
    /// Its kind without the article, for after "Unexpected": `string`, not `a string`.
    no_article: bool = false,

    fn bare(self: TokenName) TokenName {
        return .{ .tag = self.tag, .text = self.text, .no_article = true };
    }

    pub fn format(self: TokenName, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const kind: []const u8 = switch (self.tag) {
            // The pieces of a string or a symbol: the token is the text inside the quotes
            .string, .raw_string, .string_start, .string_mid, .string_end => "string",
            .symbol, .quoted_symbol, .raw_symbol, .symbol_start => "symbol",
            else => return writer.print("'{s}'", .{self.text}),
        };
        try writer.print("{s}{s}", .{ if (self.no_article) "" else "a ", kind });
    }
};

pub const ParseError = common_errors.ParseError;

pub const Precedence = enum(u8) {
    none = 0,
    assignment = 1, // = += -= etc
    rescue_mod = 2, // rescue
    ternary = 3, // ? :
    logical_or = 4, // ||
    logical_and = 5, // &&
    equality = 6, // == !=
    comparison = 7, // < <= > >=
    bitwise_or = 8, // | ^
    bitwise_and = 9, // & (CSG Intersection)
    shift = 10, // << >>
    range = 11, // .. ...
    term = 12, // + -
    factor = 13, // * / %
    unary = 14, // ! -
    exponent = 15, // **
    call = 16, // . &. () [] ::

    /// The next tighter level: what the right operand of a left-associative operator
    /// must bind at least as tightly as, so `a - (b - c)` keeps its parentheses.
    pub fn tighter(self: Precedence) Precedence {
        return @fromBackingInt(@backingInt(self) + 1);
    }
};

/// The precedence of a binary operator, shared by the parser (how far its operands
/// reach) and the formatter (which operands need parentheses).
pub fn binaryPrecedence(op: ast.BinaryOp) Precedence {
    return switch (op) {
        .logical_or => .logical_or,
        .logical_and => .logical_and,
        .equal, .not_equal => .equality,
        .less, .less_equal, .greater, .greater_equal, .spaceship => .comparison,
        .bitwise_or, .bitwise_xor => .bitwise_or,
        .bitwise_and => .bitwise_and,
        .shift_left, .shift_right => .shift,
        .add, .subtract => .term,
        .multiply, .divide, .modulo => .factor,
        .exponent => .exponent,
    };
}

const CallSuffix = struct {
    args: ast.Span,
    block: ast.NodeIndex,
    end_token: u32,
};

pub const Parser = struct {
    tokens: common_token.TokenList(Tag),
    source: []const u8,
    tok_idx: u24,
    allocator: std.mem.Allocator,
    b: ast.Builder,
    diagnostics: Diagnostics,
    comments: std.ArrayList(common_token.Comment) = .empty,
    /// Set when a comment couldn't be kept for lack of memory (keepComment).
    comments_dropped: bool = false,
    in_block_params: bool = false,
    /// Of the parameter list being parsed (enterParamList): a default's lambda has its own.
    rest_params: RestParams = .{},
    /// Set while parsing a `for` or `while` header, where `do` never opens a block (as in
    /// Ruby's condition parsing): `for x in xs do` used to read as calling `xs` with a
    /// block, which swallowed the loop's body. Brackets inside the header clear it again.
    in_loop_header: bool = false,
    /// Set while parsing a paren-less call's arguments, where `rescue` is no operator: as in
    /// Ruby, `r.push x rescue y` rescues the whole statement. It read as r.push(x rescue y).
    /// And where `do` opens no block: as in Ruby, the block of `run job do ... end` is
    /// `run`'s, the outermost such call's. It went to the last argument: to a variable, which
    /// can't be called (`test "a", skip: wip do`), or to a call that then got it in the
    /// outer one's place (`run id 4 do`). Brackets inside the arguments clear it again.
    in_command_args: bool = false,
    /// Set while parsing one item of a comma-separated list (an argument, an array element,
    /// a map value), where an assignment takes one value: `f(b = 5, 6)` passes two
    /// arguments, as in Ruby. It made `b` the array [5, 6]. A statement clears it again.
    in_list_item: bool = false,
    scope_depth: u32 = 0,
    ast_depth: usize = 0,

    /// The local variables in scope: names bound by an assignment, a parameter or
    /// `rescue => e` earlier in this or an enclosing body. A variable followed by `-1`
    /// or ` [0]` is arithmetic or indexing, while a method name followed by them takes
    /// them as its first argument (`puts -1`), as in Ruby and Crystal. The scopes mirror
    /// the resolver's: a def, lambda, block, class or module body sees the names around
    /// it and drops its own at its end, while `if`/`while`/`begin` bodies don't scope. A
    /// class or module body's own names a def in it doesn't see.
    /// Keys are slices of `source`.
    locals: std.StringHashMapUnmanaged(Binding) = .empty,
    /// The names of `locals` in the order they were bound, each with the binding it hid, so a
    /// scope drops exactly its own.
    local_order: std.ArrayList(struct { name: []const u8, hid: ?Binding }) = .empty,
    /// The innermost scope, and how many defs it is in.
    scope_kind: ScopeKind = .block,
    def_depth: u32 = 0,
    /// The names set before the source, in scope throughout it.
    earlier: *const EarlierNames = &.none,

    // --- Zero-Waste Scratch Buffers ---
    scratch_nodes: std.ArrayList(ast.NodeIndex) = .empty,
    scratch_named_args: std.ArrayList(ast.NamedArg) = .empty,
    scratch_params: std.ArrayList(ast.Param) = .empty,
    scratch_lhs_exprs: std.ArrayList(ast.LhsExpr) = .empty,
    scratch_when_branches: std.ArrayList(ast.WhenBranch) = .empty,
    scratch_rescue_clauses: std.ArrayList(ast.RescueClause) = .empty,
    scratch_strings: std.ArrayList(ast.StringId) = .empty,
    scratch_hash_entries: std.ArrayList(ast.HashEntry) = .empty,
    scratch_alias_pairs: std.ArrayList(ast.AliasPair) = .empty,

    pub fn init(tokens: common_token.TokenList(Tag), source: []const u8, allocator: std.mem.Allocator) !Parser {
        // Token indices are stored as u24 throughout the parser and AST
        if (tokens.tags.len > limits.MAX_TOKENS) return error.TooManyTokens;

        var parser = Parser{
            .tokens = tokens,
            .source = source,
            .tok_idx = 0,
            .allocator = allocator,
            .b = ast.Builder.init(allocator),
            .diagnostics = Diagnostics.init(allocator),
        };
        errdefer parser.deinit();

        // Pre-allocation heuristic: ~1 AST node per 2 tokens
        const estimated_nodes = tokens.tags.len / 2;

        // Pre-allocate AST arrays
        try parser.b.ensureTotalCapacity(allocator, estimated_nodes);

        // Pre-allocate Parser scratch buffers
        try parser.scratch_nodes.ensureTotalCapacity(allocator, estimated_nodes);
        try parser.scratch_named_args.ensureTotalCapacity(allocator, estimated_nodes / 4);
        try parser.scratch_params.ensureTotalCapacity(allocator, estimated_nodes / 8);
        try parser.scratch_lhs_exprs.ensureTotalCapacity(allocator, estimated_nodes / 8);
        try parser.scratch_when_branches.ensureTotalCapacity(allocator, estimated_nodes / 8);
        try parser.scratch_rescue_clauses.ensureTotalCapacity(allocator, estimated_nodes / 8);
        try parser.scratch_strings.ensureTotalCapacity(allocator, estimated_nodes / 4);
        try parser.scratch_hash_entries.ensureTotalCapacity(allocator, estimated_nodes / 4);
        try parser.scratch_alias_pairs.ensureTotalCapacity(allocator, estimated_nodes / 4);

        return parser;
    }

    pub fn deinit(self: *Parser) void {
        self.b.deinit();
        self.diagnostics.deinit();
        self.comments.deinit(self.allocator);
        self.locals.deinit(self.allocator);
        self.local_order.deinit(self.allocator);
        self.scratch_nodes.deinit(self.allocator);
        self.scratch_named_args.deinit(self.allocator);
        self.scratch_params.deinit(self.allocator);
        self.scratch_lhs_exprs.deinit(self.allocator);
        self.scratch_when_branches.deinit(self.allocator);
        self.scratch_rescue_clauses.deinit(self.allocator);
        self.scratch_strings.deinit(self.allocator);
        self.scratch_hash_entries.deinit(self.allocator);
        self.scratch_alias_pairs.deinit(self.allocator);
    }

    // --- O(1) Lookahead Helpers ---
    inline fn advance(self: *Parser) void {
        if (self.tok_idx < self.tokens.tags.len - 1) {
            self.tok_idx += 1;
        }
    }

    inline fn tag(self: *const Parser, lookahead: u24) Tag {
        const idx = self.tok_idx + lookahead;
        if (idx >= self.tokens.tags.len) return .eof;
        return self.tokens.tags[idx];
    }

    inline fn lexeme(self: *const Parser, lookahead: u24) []const u8 {
        const idx = self.tok_idx + lookahead;
        return self.tokens.lexeme(self.source, idx);
    }

    /// The token at `idx` as an error names it (`{f}`): as written, in quotes (`'cube'`,
    /// `')'`), or by its kind where its text is what lies inside a literal's delimiters
    /// (`a string`, `a symbol`): that text reads as a name it isn't (`x.:a` found 'a'), and
    /// may be nothing at all (`x.""` found '').
    fn tokenName(self: *const Parser, idx: usize) TokenName {
        return .{ .tag = if (idx < self.tokens.tags.len) self.tokens.tags[idx] else .eof, .text = self.tokens.lexeme(self.source, idx) };
    }

    fn getLoc(self: *const Parser, idx: u24) ast.Location {
        if (idx >= self.tokens.starts.len) return .{ .offset = 0, .length = 0, .file_id = 0 };
        return .{
            .offset = self.tokens.starts[idx],
            .length = self.tokens.lengths[idx],
            .file_id = 0,
        };
    }

    /// Whether the lexer made `t` for text it couldn't read.
    fn isLexError(t: Tag) bool {
        return switch (t) {
            .invalid, .unterminated_string, .unterminated_heredoc, .runs_into_heredoc, .interpolation_too_deep => true,
            else => false,
        };
    }

    /// The node of the string piece or quoted symbol `raw` (token `tok`), `node_tag` `.string` or
    /// `.symbol`, its escapes decoded. An invalid escape is reported where it is and leaves
    /// an invalid node.
    fn quotedNode(self: *Parser, node_tag: ast.Tag, raw: []const u8, tok: u24) ParseError!ast.NodeIndex {
        var problem: string_escape.Problem = undefined;
        return self.b.quotedNode(node_tag, raw, tok, &problem) catch |err| switch (err) {
            error.InvalidEscape => {
                self.reportEscape(self.getLoc(tok), problem);
                return self.b.invalidNode(tok) catch ParseError.OutOfMemory;
            },
            error.OutOfMemory => ParseError.OutOfMemory,
        };
    }

    /// The string of the heredoc opened at token `tok`: its body, which `<<~` strips of
    /// its least indented line's indentation.
    fn heredocNode(self: *Parser, tok: u24) ParseError!ast.NodeIndex {
        const heredoc = self.tokens.heredoc(tok);
        const body = self.source[heredoc.body_start..heredoc.bodyEnd()];
        const strip_indent = self.tokens.lexeme(self.source, tok)[2] == '~'; // `<<~NAME`
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(self.allocator);
        var problem: string_escape.Problem = undefined;
        string_escape.unescapeHeredocInto(&text, self.allocator, body, strip_indent, &problem) catch |err| switch (err) {
            error.InvalidEscape => {
                var body_loc = self.getLoc(tok);
                body_loc.offset = heredoc.body_start;
                self.reportEscape(body_loc, problem);
                return self.b.invalidNode(tok) catch ParseError.OutOfMemory;
            },
            error.OutOfMemory => return ParseError.OutOfMemory,
        };
        return self.b.stringNode(text.items, tok) catch ParseError.OutOfMemory;
    }

    /// Reports the invalid escape `problem` found in the string text at `text_loc`, at the escape.
    fn reportEscape(self: *Parser, text_loc: ast.Location, problem: string_escape.Problem) void {
        var loc = text_loc;
        loc.offset += @intCast(problem.offset);
        loc.length = @intCast(problem.len);
        switch (problem.kind) {
            .unknown => if (problem.value > 0 and problem.value < 0x80 and std.ascii.isPrint(@intCast(problem.value)))
                self.reportError(loc, .@"invalid-escape", "Unknown escape '\\{c}' in a string; write '\\\\' for a backslash", .{@as(u8, @intCast(problem.value))})
            else
                self.reportError(loc, .@"invalid-escape", "A backslash in a string must start an escape (\\n, \\t, \\u{{...}} and the like); write '\\\\' for a backslash", .{}),
            .malformed_unicode => self.reportError(loc, .@"invalid-escape", "'\\u' takes 4 hex digits (\\u00e9) or 1 to 6 in braces (\\u{{1F600}})", .{}),
            .surrogate => self.reportError(loc, .@"invalid-escape", "U+{X:0>4} is a UTF-16 surrogate, not a character", .{problem.value}),
            .beyond_unicode => self.reportError(loc, .@"invalid-escape", "U+{X} is past the last Unicode character, U+10FFFF", .{problem.value}),
        }
    }

    /// Reports what the lexer couldn't read at token `idx`. Every such token used to be
    /// reported as "Interpolation depth exceeded", and an unclosed string or heredoc not at all.
    fn reportLexError(self: *Parser, idx: u24) void {
        const loc = self.getLoc(idx);
        const text = self.tokens.lexeme(self.source, idx);
        switch (self.tokens.tags[idx]) {
            .invalid => self.reportError(loc, .@"unexpected-character", "Unexpected character '{s}'", .{text}),
            .unterminated_string => self.reportError(loc, .@"unterminated-string", "This string is never closed before the end of the file", .{}),
            .unterminated_heredoc => self.reportError(loc, .@"unterminated-heredoc", "This heredoc is never closed: no line '{s}' before the end of the file", .{text}),
            .runs_into_heredoc => self.reportError(loc, .@"runs-into-heredoc", "This runs onto the next line, where the heredoc opened on this line has its body; end it on this line", .{}),
            .interpolation_too_deep => self.reportError(loc, .@"nesting-too-deep", "Interpolation depth exceeded", .{}),
            else => unreachable,
        }
    }

    pub fn reportError(self: *Parser, loc: ast.Location, code: Code, comptime fmt: []const u8, args: anytype) void {
        // Prevent duplicate errors at the exact same token offset
        if (self.diagnostics.list.items.len > 0) {
            const last = self.diagnostics.list.items[self.diagnostics.list.items.len - 1];
            if (last.loc.offset == loc.offset) return;
        }
        self.diagnostics.add(loc, code, fmt, args);
    }

    /// Every construct that nests the AST (expressions, statements, blocks, elsif
    /// chains, infix chains) must pass through here. The resolver, visitor and
    /// compiler walk the tree recursively without their own stack guards, so
    /// bounding tree depth here is what keeps them from overflowing the stack.
    /// Caller pairs a successful call with `defer self.ast_depth -= 1`.
    fn enterNesting(self: *Parser) ParseError!void {
        if (self.ast_depth >= limits.MAX_AST_DEPTH) {
            self.reportError(self.getLoc(self.tok_idx), .@"nesting-too-deep", "Maximum AST depth exceeded", .{});
            return ParseError.AstTooDeep;
        }
        self.ast_depth += 1;
    }

    /// A lambda's or block's body (and the script), a def's, or a class's or module's.
    const ScopeKind = enum { block, def, namespace };

    /// Where a name of `locals` was bound: in how many defs, and whether straight in a class
    /// or module body, whose names end at a def in it.
    const Binding = struct { def_depth: u32, in_namespace: bool };

    const OuterScope = struct { names: usize, kind: ScopeKind };

    /// Opens a def, lambda, block, class or module body (imports are top-level only, and
    /// the names bound inside end with it). Pair with `defer self.leaveScope(scope)`.
    fn enterScope(self: *Parser, kind: ScopeKind) OuterScope {
        defer self.scope_kind = kind;
        self.scope_depth += 1;
        if (kind == .def) self.def_depth += 1;
        return .{ .names = self.local_order.items.len, .kind = self.scope_kind };
    }

    fn leaveScope(self: *Parser, outer: OuterScope) void {
        while (self.local_order.items.len > outer.names) {
            const bound = self.local_order.pop().?;
            if (bound.hid) |hid| self.locals.getPtr(bound.name).?.* = hid else _ = self.locals.remove(bound.name);
        }
        if (self.scope_kind == .def) self.def_depth -= 1;
        self.scope_kind = outer.kind;
        self.scope_depth -= 1;
    }

    fn declareLocal(self: *Parser, name_tok: u24) ParseError!void {
        const name = self.tokens.lexeme(self.source, name_tok);
        if (self.isLocal(name)) return;
        try self.local_order.ensureUnusedCapacity(self.allocator, 1);
        const hid = try self.locals.fetchPut(self.allocator, name, .{ .def_depth = self.def_depth, .in_namespace = self.scope_kind == .namespace });
        self.local_order.appendAssumeCapacity(.{ .name = name, .hid = if (hid) |entry| entry.value else null });
    }

    /// Whether `name` is a local in scope here.
    fn isLocal(self: *const Parser, name: []const u8) bool {
        const binding = self.locals.get(name) orelse return false;
        return !binding.in_namespace or binding.def_depth == self.def_depth;
    }

    /// A constant, `@field`, `@@class_var`, `$global` or a local in scope: a value, never
    /// a call, where the two would read differently (`x -1`, `X [0]`).
    fn isVariable(self: *const Parser, name_tok: u24) bool {
        const name = self.tokens.lexeme(self.source, name_tok);
        return identifier.kindOf(name) != .local or self.isLocal(name) or self.earlier.isVariable(name);
    }

    fn spaceBefore(self: *const Parser, tok: u24) bool {
        if (tok == 0 or tok >= self.tokens.starts.len) return false;
        return self.tokens.starts[tok] > self.tokens.starts[tok - 1] + self.tokens.lengths[tok - 1];
    }

    /// `name(`: the parentheses hold the call's arguments. With a space, `puts (x).y`,
    /// they only group its first argument, as in Ruby and Crystal.
    fn atParenArgs(self: *const Parser) bool {
        return self.tag(0) == .l_paren and !self.spaceBefore(self.tok_idx);
    }

    /// A `do` or `{` block follows (never `do` in a loop header, or in a paren-less call's
    /// arguments, whose `do` is that call's: `{` binds to the nearest call, as in Ruby).
    fn atBlock(self: *const Parser) bool {
        return self.tag(0) == .l_brace or (self.tag(0) == .keyword_do and !self.in_loop_header and !self.in_command_args);
    }

    /// The flags a bracket ends, as they were outside it.
    const Outer = struct { loop_header: bool, command_args: bool, block_params: bool };

    /// Clears the flags that hold until a bracket opens, within `( )`, `[ ]`, `{ }`, a
    /// lambda or a block: `do` opens blocks again in a loop header (`for x in (xs.map do |v|
    /// v end)`), `rescue` is the modifier again in a call's arguments, and `|` an operator
    /// again in a block's parameters (`|a = (x | y)|`). Pair with
    /// `defer self.leaveBrackets(outer)`.
    fn enterBrackets(self: *Parser) Outer {
        defer {
            self.in_loop_header = false;
            self.in_command_args = false;
            self.in_block_params = false;
        }
        return .{ .loop_header = self.in_loop_header, .command_args = self.in_command_args, .block_params = self.in_block_params };
    }

    fn leaveBrackets(self: *Parser, outer: Outer) void {
        self.in_loop_header = outer.loop_header;
        self.in_command_args = outer.command_args;
        self.in_block_params = outer.block_params;
    }

    /// The expression of a `for` or `while` header, which ends at the line break or `;`.
    /// Ruby also accepts `for x in xs do` and `while cond do`; KupCAD doesn't, and says so.
    fn parseLoopHeader(self: *Parser) ParseError!ast.NodeIndex {
        const outer = self.in_loop_header;
        self.in_loop_header = true;
        defer self.in_loop_header = outer;
        const expr = try self.parseExpression(.none);
        if (self.tag(0) == .keyword_do) {
            self.reportError(self.getLoc(self.tok_idx), .@"misplaced-do", "A loop header ends at the line break; remove this 'do'", .{});
            return ParseError.UnexpectedToken;
        }
        return expr;
    }

    /// Skips what is left of a statement that failed (which started at `from`): to its line's
    /// end, `;`, or a keyword that starts another. Past one token at least when it took none,
    /// to move on; else not past the line's end, which the next statement may follow.
    pub fn synchronize(self: *Parser, from: u24) void {
        if (self.tok_idx == from) self.advance();
        while (self.tag(0) != .eof) {
            if (self.tag(0) == .newline or self.tag(0) == .semicolon) return;

            switch (self.tag(0)) {
                .keyword_class, .keyword_def, .keyword_module, .keyword_if, .keyword_unless, .keyword_case, .keyword_while, .keyword_until, .keyword_for, .keyword_return, .keyword_begin, .keyword_import, .keyword_export => return,
                else => self.advance(),
            }
        }
    }

    fn expect(self: *Parser, expected: Tag) ParseError!u24 {
        if (self.tag(0) == expected) {
            const captured_idx = self.tok_idx;
            self.advance();
            return captured_idx;
        }
        self.reportExpected(expected.describe());
        return ParseError.UnexpectedToken;
    }

    /// Reports that `what` (`')'`, `a name`) should come where the current token is, naming
    /// that token as written, or the end of its line or of the file.
    fn reportExpected(self: *Parser, what: []const u8) void {
        const loc = self.getLoc(self.tok_idx);
        const found = self.tag(0);
        if (found.text() != null or found == .eof or found == .newline) {
            self.reportError(loc, .@"unexpected-token", "Expected {s}, but found {s}", .{ what, found.describe() });
        } else {
            self.reportError(loc, .@"unexpected-token", "Expected {s}, but found {f}", .{ what, self.tokenName(self.tok_idx) });
        }
    }

    /// Keeps the comment at the current token, for the formatter. One lost to out-of-memory
    /// sets `comments_dropped`, which fails the parse (Document): it was logged and dropped,
    /// and the formatter then deleted it.
    fn keepComment(self: *Parser) void {
        self.comments.append(self.allocator, .{
            .lexeme = self.lexeme(0),
            .loc = self.getLoc(self.tok_idx),
        }) catch {
            self.comments_dropped = true;
        };
    }

    fn skipIgnored(self: *Parser) void {
        while (self.tag(0) == .newline or self.tag(0) == .comment or self.tag(0) == .semicolon) {
            if (self.tag(0) == .comment) self.keepComment();
            self.advance();
        }
    }

    fn skipComments(self: *Parser) void {
        while (self.tag(0) == .comment) {
            self.keepComment();
            self.advance();
        }
    }

    /// A method chain continued on the next line (`.foo`, `&.foo`): see skipIgnoredBefore.
    fn skipNewlinesIfChainedCall(self: *Parser) bool {
        return self.skipIgnoredBefore(&.{ .dot, .ampersand_dot });
    }

    /// Peeks through line breaks and comments. If the next real token is one of `tags`,
    /// consumes them (keeping the comments) and returns true; otherwise leaves the stream
    /// untouched, so the line break still ends the statement.
    fn skipIgnoredBefore(self: *Parser, tags: []const Tag) bool {
        var lookahead: u24 = 0;
        while (self.tag(lookahead) == .newline or self.tag(lookahead) == .comment or self.tag(lookahead) == .semicolon) {
            lookahead += 1;
        }

        if (std.mem.findScalar(Tag, tags, self.tag(lookahead)) != null) {
            while (lookahead > 0) {
                if (self.tag(0) == .comment) self.keepComment();
                self.advance();
                lookahead -= 1;
            }
            return true;
        }
        return false;
    }

    /// `=`, or an operator that assigns its result (`+=`, `||=`, ...: tagToAssignmentOp).
    fn isAssignmentOp(t: Tag) bool {
        return t == .equal or tagToAssignmentOp(t) != null;
    }

    /// The operation a compound assignment applies (`+=` adds); null for any other token.
    fn tagToAssignmentOp(t: Tag) ?ast.BinaryOp {
        return switch (t) {
            .plus_equal => .add,
            .minus_equal => .subtract,
            .star_equal => .multiply,
            .slash_equal => .divide,
            .percent_equal => .modulo,
            .star_star_equal => .exponent,
            .or_or_equal => .logical_or,
            .and_and_equal => .logical_and,
            .ampersand_equal => .bitwise_and,
            .pipe_equal => .bitwise_or,
            .caret_equal => .bitwise_xor,
            .less_less_equal => .shift_left,
            .greater_greater_equal => .shift_right,
            else => null,
        };
    }

    // Generic zero-waste list parser mapping directly to scratch buffers
    inline fn parseCommaSeparated(
        self: *Parser,
        comptime ItemType: type,
        scratch_list: *std.ArrayList(ItemType),
        comptime parseItemFn: fn (*Parser) ParseError!ItemType,
        end_tag: Tag,
    ) ParseError![]const ItemType {
        const start_idx = scratch_list.items.len;
        while (self.tag(0) != end_tag and self.tag(0) != .eof) {
            self.skipIgnored();
            if (self.tag(0) == end_tag) break;
            try scratch_list.append(self.allocator, try parseItemFn(self));
            self.skipIgnored();
            if (self.tag(0) == .comma) {
                self.advance();
                self.skipIgnored();
            } else {
                break;
            }
        }
        self.skipIgnored();
        return scratch_list.items[start_idx..];
    }

    pub fn parseBlock(self: *Parser, end_tags: []const Tag) ParseError!ast.NodeIndex {
        return self.parseBody(.empty, end_tags, self.tok_idx);
    }

    /// The statements up to one of `end_tags`, as a block of `params` (a call's block's, a
    /// Span of Param) whose main token is `start_tok`.
    fn parseBody(self: *Parser, params: ast.Span, end_tags: []const Tag, start_tok: u24) ParseError!ast.NodeIndex {
        try self.enterNesting();
        defer self.ast_depth -= 1;

        const s_len = self.scratch_nodes.items.len;
        defer self.scratch_nodes.shrinkRetainingCapacity(s_len);
        while (self.tag(0) != .eof) {
            self.skipIgnored();
            const stmt_start = self.tok_idx;
            const reported = self.diagnostics.list.items.len;
            var is_end = false;
            for (end_tags) |end_tag| {
                if (self.tag(0) == end_tag) {
                    is_end = true;
                    break;
                }
            }
            if (is_end) break;
            if (self.tag(0) == .eof) break;
            if (self.parseStatement()) |parsed_stmt| {
                try self.scratch_nodes.append(self.allocator, parsed_stmt);
                // `puts 1 2` used to run as `puts 1` and then `2`; Ruby rejects it too.
                if (!self.atStatementEnd(end_tags)) {
                    self.reportError(self.getLoc(self.tok_idx), .@"unexpected-token", "Expected a line break or ';' before {f}", .{self.tokenName(self.tok_idx)});
                    self.synchronize(stmt_start);
                }
            } else |err| {
                // Depth errors abort the whole parse: recovering would just re-hit the
                // limit on every following nested statement and flood diagnostics.
                if (err == ParseError.OutOfMemory or err == ParseError.AstTooDeep) return err;
                // A statement that failed says why: where it gave no reason, what it stopped at
                if (self.diagnostics.list.items.len == reported) self.reportUnexpected();
                self.synchronize(stmt_start);
            }
        }
        const end_tok = self.tok_idx;
        return self.b.block(params, self.scratch_nodes.items[s_len..], end_tok, start_tok) catch ParseError.OutOfMemory;
    }

    /// The token a statement stopped at, said: the line's (or the file's) end after what came
    /// before it, or the token.
    fn reportUnexpected(self: *Parser) void {
        const at = self.getLoc(self.tok_idx);
        const before: TokenName = if (self.tok_idx > 0) self.tokenName(self.tok_idx - 1) else .{ .tag = .eof, .text = "" };
        switch (self.tag(0)) {
            .newline, .semicolon, .comment => self.reportError(at, .@"unexpected-token", "The statement ends too soon: something should follow {f}", .{before}),
            .eof => self.reportError(at, .@"unexpected-token", "The file ends too soon: something should follow {f}", .{before}),
            else => self.reportError(at, .@"unexpected-token", "Unexpected {f}", .{self.tokenName(self.tok_idx).bare()}),
        }
    }

    /// Whether a statement may end here: at a line break, `;`, a comment, the end of the
    /// file, or one of the tokens that close the enclosing block (`end`, `}`, `else`, ...).
    fn atStatementEnd(self: *const Parser, end_tags: []const Tag) bool {
        switch (self.tag(0)) {
            .newline, .semicolon, .comment, .eof => return true,
            else => {},
        }
        return std.mem.findScalar(Tag, end_tags, self.tag(0)) != null;
    }

    pub fn parseStatement(self: *Parser) ParseError!ast.NodeIndex {
        // No depth accounting here: the statement parsers that nest (if/def/class/
        // ...) and parseExpression count themselves, keeping the count ~1:1 with
        // real tree depth so legitimately deep code isn't rejected early.
        self.skipIgnored();
        const start_idx = self.tok_idx;
        const outer_list_item = self.in_list_item;
        self.in_list_item = false;
        defer self.in_list_item = outer_list_item;

        var stmt = switch (self.tag(0)) {
            .keyword_import => try self.parseImportOrExportStatement(false),
            .keyword_export => try self.parseImportOrExportStatement(true),
            .keyword_if => try self.parseIfOrUnless(false),
            .keyword_unless => try self.parseIfOrUnless(true),
            .keyword_case => try self.parseCaseStatement(),
            .keyword_while, .keyword_until => try self.parseWhileStatement(),
            .keyword_for => try self.parseForStatement(),
            .keyword_def => try self.parseDefStatement(false),
            .keyword_private => {
                self.advance();
                if (self.tag(0) != .keyword_def) return ParseError.UnexpectedToken;

                return try self.parseDefStatement(true);
            },
            .keyword_public => {
                self.advance();
                if (self.tag(0) != .keyword_def) return ParseError.UnexpectedToken;

                return try self.parseDefStatement(false);
            },
            .keyword_class => try self.parseClassStatement(),
            .keyword_module => try self.parseModuleStatement(),
            .keyword_return => try self.parseReturnStatement(),
            .keyword_break => try self.parseBreakStatement(),
            .keyword_next => try self.parseNextStatement(),
            .keyword_begin => try self.parseBeginStatement(),
            else => try self.parseExprOrMultiAssign(),
        };

        if (self.tag(0) == .keyword_if or self.tag(0) == .keyword_unless or self.tag(0) == .keyword_while or self.tag(0) == .keyword_until) {
            const mod_tag = self.tag(0);
            const mod_tok = self.tok_idx;
            self.advance();
            const cond = try self.parseExpression(.none);
            const stmt_main_token = self.b.tree.getNode(stmt).?.main_token;
            const s_len = self.scratch_nodes.items.len;
            defer self.scratch_nodes.shrinkRetainingCapacity(s_len);
            try self.scratch_nodes.append(self.allocator, stmt);
            const end_tok = self.tok_idx;
            const then_block = self.b.block(.empty, self.scratch_nodes.items[s_len..], end_tok, stmt_main_token) catch return ParseError.OutOfMemory;

            if (mod_tag == .keyword_if or mod_tag == .keyword_unless) {
                stmt = self.b.ifStmt(cond, then_block, .none, mod_tag == .keyword_unless, end_tok, mod_tok) catch return ParseError.OutOfMemory;
            } else {
                stmt = self.b.whileStmt(cond, then_block, mod_tag == .keyword_until, mod_tok) catch return ParseError.OutOfMemory;
            }
        }

        // Infinite Loop Prevention: Trigger sync if parsing failed to consume any tokens
        if (self.tok_idx == start_idx) {
            return ParseError.InvalidExpression;
        }

        return stmt;
    }

    fn parseExprOrMultiAssign(self: *Parser) ParseError!ast.NodeIndex {
        const t0 = self.tag(0);
        const t1 = self.tag(1);
        const is_multi = if ((t0 == .ident or t0 == .constant or t0 == .star) and (t1 == .comma or t1 == .ident)) self.isMultipleAssignmentStatement() else false;
        if (is_multi) {
            const start_tok = self.tok_idx;
            const s_len = self.scratch_lhs_exprs.items.len;
            defer self.scratch_lhs_exprs.shrinkRetainingCapacity(s_len);

            while (self.tag(0) != .newline and self.tag(0) != .semicolon and self.tag(0) != .eof and self.tag(0) != .keyword_then) {
                if (isAssignmentOp(self.tag(0))) break;

                var mod: ?ast.ArgModifier = null;

                if (self.tag(0) == .star) {
                    mod = .splat;
                    self.advance();
                }

                if (self.tag(0) == .ident or self.tag(0) == .constant) {
                    try self.scratch_lhs_exprs.append(self.allocator, .{ .name = try self.b.intern(self.lexeme(0)), .modifier = mod });
                    try self.declareLocal(self.tok_idx);
                    self.advance();
                } else return ParseError.UnexpectedToken;

                if (self.tag(0) == .comma) {
                    self.advance();
                } else break;
            }

            if (!isAssignmentOp(self.tag(0))) return ParseError.UnexpectedToken;
            // `a, b += 1` was taken for `a, b = 1`: the operator was parsed, then never applied
            if (self.tag(0) != .equal) {
                self.reportError(self.getLoc(self.tok_idx), .@"invalid-assignment", "Several names take `=` alone, not `{s}`: give each its own (`a {s} 1`)", .{ self.lexeme(0), self.lexeme(0) });
                return ParseError.InvalidExpression;
            }
            self.advance();
            const val_node = try self.parseExpressionList();
            const span = try self.b.addLhsExprs(self.scratch_lhs_exprs.items[s_len..]);
            return self.b.multipleAssignment(span, val_node, start_tok) catch ParseError.OutOfMemory;
        }
        return try self.parseExpression(.none);
    }

    fn parseLambda(self: *Parser) ParseError!ast.NodeIndex {
        const outer = self.enterBrackets();
        defer self.leaveBrackets(outer);
        const start_tok = try self.expect(.minus_greater);
        const scope = self.enterScope(.block);
        defer self.leaveScope(scope);
        const params = try self.parseParenParams();
        self.skipIgnored();

        var body: ast.NodeIndex = .none;
        if (self.tag(0) == .l_brace) {
            self.advance();
            body = try self.parseBlock(&.{.r_brace});
            _ = try self.expect(.r_brace);
        } else if (self.tag(0) == .keyword_do) {
            self.advance();
            body = try self.parseBlock(&.{.keyword_end});
            _ = try self.expect(.keyword_end);
        } else {
            return ParseError.UnexpectedToken;
        }
        return self.b.lambdaExpr(params, body, start_tok) catch ParseError.OutOfMemory;
    }

    fn parseAssignmentExpr(self: *Parser, left: ast.NodeIndex) ParseError!ast.NodeIndex {
        const op_tag = self.tag(0);
        const op_tok = self.tok_idx;
        // Bound before its value is parsed, as the resolver declares it.
        if (self.b.tree.getNode(left)) |target| {
            if (target.tag == .identifier) try self.declareLocal(target.main_token);
        }
        self.advance();
        const value = if (self.in_list_item) try self.parseExpression(.none) else try self.parseExpressionList();
        const left_node = self.b.tree.getNode(left) orelse return ParseError.InvalidExpression;
        switch (left_node.tag) {
            .identifier => {
                return self.b.assignment(self.b.tree.stringId(left_node), tagToAssignmentOp(op_tag), value, left_node.main_token) catch ParseError.OutOfMemory;
            },
            .method_call => {
                const mc = self.b.tree.methodCall(left_node);
                // An attribute is a name on a receiver, without parentheses: `part.size = 2`.
                // A call (`f() = 1`, `part.size() += 1`) was taken for one too, and `f()`, with
                // no receiver, reached the compiler as an attribute of nothing (the fuzzer). A
                // value's call (`(f)()`) has no name, and its name token is the value's own,
                // so the parenthesis after it wasn't seen: it was an attribute of no name,
                // which the formatter wrote as the call it is (the fuzzer again)
                const named = self.b.tree.getString(mc.method_name).len > 0;
                if (mc.receiver != .none and named and mc.args.start == mc.args.end and mc.block == .none and self.tokens.tags[mc.name_token + 1] != .l_paren) {
                    return self.b.propertyAssignment(mc.receiver, mc.method_name, tagToAssignmentOp(op_tag), value, left_node.main_token) catch ParseError.OutOfMemory;
                }
                self.reportError(self.getLoc(op_tok), .@"invalid-assignment", "A call gives a value but holds none: assign to a variable, an attribute (`part.size = 2`) or an element (`list[0] = 2`)", .{});
                return ParseError.InvalidExpression;
            },
            .index_access => {
                const ia = self.b.tree.indexAccess(left_node);
                return self.b.indexAssignment(ia.target, ia.index, tagToAssignmentOp(op_tag), value, left_node.main_token) catch ParseError.OutOfMemory;
            },
            else => {},
        }
        self.reportError(self.getLoc(op_tok), .@"invalid-expression", "Invalid expression starting with '{s}'", .{self.tokens.lexeme(self.source, op_tok)});
        return ParseError.InvalidExpression;
    }

    fn parseBinary(self: *Parser, left: ast.NodeIndex) ParseError!ast.NodeIndex {
        const tok_idx = self.tok_idx;
        const tok_tag = self.tag(0);
        self.advance();
        if (tok_tag == .dot_dot or tok_tag == .dot_dot_dot) {
            return self.b.range(left, try self.parseExpression(.range), .none, (tok_tag == .dot_dot_dot), tok_idx) catch ParseError.OutOfMemory;
        }
        const op = tagToBinaryOp(tok_tag) orelse return ParseError.InvalidExpression;
        // `**` is right-associative: its right operand takes another `**`.
        const prec = binaryPrecedence(op);
        const next_prec: Precedence = if (op == .exponent) @fromBackingInt(@backingInt(prec) - 1) else prec;
        const left_main_token = self.b.tree.getNode(left).?.main_token;
        return self.b.binary(op, left, try self.parseExpression(next_prec), left_main_token) catch ParseError.OutOfMemory;
    }

    fn parseTernary(self: *Parser, condition: ast.NodeIndex) ParseError!ast.NodeIndex {
        _ = try self.expect(.question);
        const then_branch = try self.parseExpression(.none);
        _ = try self.expect(.colon);
        const else_branch = try self.parseExpression(.none);
        const cond_main_token = self.b.tree.getNode(condition).?.main_token;
        return self.b.ternary(condition, then_branch, else_branch, cond_main_token) catch ParseError.OutOfMemory;
    }

    /// `target[index]`. An assignment to it (`list[0] = 2`) is parseAssignmentExpr's, as any
    /// other's: parsed here too, it took the rest of an argument list as its value
    /// (`f(a[0] = 5, 6)` passed one argument, `a[0]` being `[5, 6]`).
    fn parseIndexAccess(self: *Parser, target: ast.NodeIndex) ParseError!ast.NodeIndex {
        _ = try self.expect(.l_bracket);
        const target_main_token = self.b.tree.getNode(target).?.main_token;
        const index = try self.parseExpressionList();
        _ = try self.expect(.r_bracket);
        return self.b.indexAccess(target, index, target_main_token) catch ParseError.OutOfMemory;
    }

    fn parseBlockClosure(self: *Parser) ParseError!ast.NodeIndex {
        const outer = self.enterBrackets();
        defer self.leaveBrackets(outer);
        const is_brace = (self.tag(0) == .l_brace);
        const start_tok = if (is_brace) try self.expect(.l_brace) else try self.expect(.keyword_do);
        const scope = self.enterScope(.block);
        defer self.leaveScope(scope);

        var params: ast.Span = .empty;
        if (self.tag(0) == .pipe) {
            self.advance();

            // `|` closes the list here, not an operator (but within brackets: enterBrackets)
            self.in_block_params = true;
            const outer_list = self.enterParamList();
            const s_len = self.scratch_params.items.len;
            defer self.scratch_params.shrinkRetainingCapacity(s_len);
            const elements = try self.parseCommaSeparated(ast.Param, &self.scratch_params, parseParam, .pipe);
            self.rest_params = outer_list;
            self.in_block_params = false;
            try self.checkParamCount(elements.len);
            _ = try self.expect(.pipe);
            params = try self.b.addParams(elements);
        }

        const block_node = try self.parseBody(params, if (is_brace) &.{.r_brace} else &.{.keyword_end}, start_tok);
        _ = try self.expect(if (is_brace) .r_brace else .keyword_end);
        return block_node;
    }

    fn parseBeginStatement(self: *Parser) ParseError!ast.NodeIndex {
        try self.enterNesting();
        defer self.ast_depth -= 1;
        const start_tok = try self.expect(.keyword_begin);
        self.skipIgnored();
        const body = try self.parseBlock(&.{ .keyword_rescue, .keyword_ensure, .keyword_end });
        const payload = try self.parseRescueAndEnsure();
        _ = try self.expect(.keyword_end);
        return self.b.beginStmt(body, payload.rescues, payload.ensure_body, start_tok) catch ParseError.OutOfMemory;
    }

    /// One entry of an import or export list: `name` or `Mod::Name`, then `as alias` if
    /// given. A line break after the name ends a bare `export m1` rather than being skipped
    /// in search of `as` (that ran `export m1` into the next line's statement).
    fn parseAliasPair(self: *Parser) ParseError!void {
        const orig_id = try self.parseScopedName();
        var alias_id = orig_id;

        if (self.skipIgnoredBefore(&.{.keyword_as})) {
            self.advance();
            self.skipIgnored();
            if (self.tag(0) != .ident and self.tag(0) != .constant) return ParseError.UnexpectedToken;
            alias_id = try self.b.intern(self.lexeme(0));
            self.advance();
        }
        try self.scratch_alias_pairs.append(self.allocator, .{ .original = orig_id, .alias = alias_id });
    }

    fn parseImportOrExportStatement(self: *Parser, is_export: bool) ParseError!ast.NodeIndex {
        if (self.scope_depth > 0) {
            self.reportError(self.getLoc(self.tok_idx), .@"misplaced-import", "Import and Export statements are only allowed at the top level", .{});
            return ParseError.InvalidExpression;
        }

        const start_tok = try self.expect(if (is_export) .keyword_export else .keyword_import);
        const s_len = self.scratch_alias_pairs.items.len;
        defer self.scratch_alias_pairs.shrinkRetainingCapacity(s_len);

        var path_node: ast.StringId = .none;
        var attributes: ast.NodeIndex = .none;
        var has_from = false;
        const braced = self.tag(0) == .l_brace;

        if (braced) {
            self.advance();
            while (self.tag(0) != .r_brace and self.tag(0) != .eof) {
                self.skipIgnored();
                try self.parseAliasPair();
                self.skipIgnored(); // line breaks are fine inside the braces
                if (self.tag(0) == .comma) self.advance() else break;
            }
            self.skipIgnored();
            _ = try self.expect(.r_brace);

            // Make 'from' optional for braced export statements
            if (self.tag(0) == .keyword_from) {
                self.advance();
                has_from = true;
            }
        } else if (self.tag(0) == .constant or self.tag(0) == .ident) {
            while (true) {
                self.skipIgnored(); // after a comma
                try self.parseAliasPair();
                if (self.tag(0) == .comma) self.advance() else break;
            }

            if (self.tag(0) == .keyword_from) {
                self.advance();
                has_from = true;
            }
        } else if (self.tag(0) == .string or self.tag(0) == .raw_string) {
            has_from = true;
        } else {
            return ParseError.UnexpectedToken;
        }

        if (has_from) {
            // In single quotes or double: a path is its text either way.
            const path_idx = if (self.tag(0) == .raw_string) self.tok_idx else try self.expect(.string);
            if (path_idx == self.tok_idx) self.advance(); // the raw string, which expect didn't take
            path_node = try self.b.intern(self.tokens.lexeme(self.source, path_idx));
            // An empty path names no file, and interns to `.none`: the id of a statement
            // with no `from` at all, which is how the tree's readers would take it.
            if (path_node == .none) {
                self.reportError(self.getLoc(path_idx), .@"import-without-from", "{s} path is empty: name the file, as in `from \"./part.kup\"`", .{if (is_export) "An export's" else "An import's"});
                return ParseError.UnexpectedToken;
            }
            // `with { ... }` may follow on the next line; otherwise the line break ends the import.
            if (self.skipIgnoredBefore(&.{.keyword_with})) {
                self.advance();
                attributes = try self.parseHashLiteral();
            }
            // A file gives one value, named bare. In braces, names are keys a JSON file's object
            // has; a mesh has none (`import { teeth } from "./gears.json"` was the whole file).
            const kind = self.importKind(attributes, path_node);
            const names = self.scratch_alias_pairs.items.len - s_len;
            if (braced and !kind.hasKeys()) {
                self.reportError(self.getLoc(start_tok), .@"file-import-names", "A file of type \"{s}\" gives one value, with no names in it: name it without braces, as in `import part from \"./part.{s}\"`", .{ kind.typeName(), kind.extension() });
            } else if (!braced and kind != .module and names > 1) {
                self.reportError(self.getLoc(start_tok), .@"file-import-names", "A file (type \"{s}\") gives one value; name one variable for it", .{kind.typeName()});
            }
        } else if (!is_export) {
            self.reportError(self.getLoc(start_tok), .@"import-without-from", "Import statement missing 'from' path", .{});
            return ParseError.UnexpectedToken;
        }

        const span = try self.b.addAliasPairs(self.scratch_alias_pairs.items[s_len..]);
        if (is_export) {
            return self.b.exportStmt(span, path_node, attributes, braced, start_tok) catch ParseError.OutOfMemory;
        } else {
            return self.b.importStmt(span, path_node, attributes, braced, start_tok) catch ParseError.OutOfMemory;
        }
    }

    /// What an import of `path` reads (import_kind.ofImport), reporting what is wrong with its
    /// `with { }`: a key it doesn't take, a type that names nothing it reads, an option that
    /// isn't a literal or isn't for this kind of file.
    fn importKind(self: *Parser, attributes: ast.NodeIndex, path: ast.StringId) import_kind.Kind {
        const tree = &self.b.tree;
        const kind = switch (import_kind.readAttributes(tree, attributes)) {
            .given => |given| given.kind orelse import_kind.ofPath(tree.getString(path)),
            .invalid => import_kind.ofPath(tree.getString(path)),
        };
        const bad = import_kind.check(tree, attributes, kind) orelse return kind;
        const loc = self.getLoc(tree.getNode(bad.node).?.main_token);
        const code: Code = .@"import-attribute";
        switch (bad.problem) {
            .unknown_key => if (bad.name.len > 0)
                self.reportError(loc, code, "An import's `with {{ }}` takes " ++ import_kind.KEY_NAMES ++ ", not `{s}`", .{bad.name})
            else
                self.reportError(loc, code, "An import's `with {{ }}` takes " ++ import_kind.KEY_NAMES, .{}),
            .key_twice => self.reportError(loc, code, "An import's `{s}` is given twice", .{bad.name}),
            .not_a_name => self.reportError(loc, code, "An import's `type` is a string or a symbol, as in `type: \"json\"`", .{}),
            .unknown_type => self.reportError(loc, code, "An import's `type` is " ++ import_kind.TYPE_NAMES ++ ", not \"{s}\"", .{bad.name}),
            .bad_value => {
                const option = std.meta.stringToEnum(import_kind.Option, bad.name).?;
                self.reportError(loc, code, "An import's `{s}` takes a literal, as in {s}: the file is read before the script runs", .{ bad.name, option.example() });
            },
            .not_for_kind => {
                const option = std.meta.stringToEnum(import_kind.Option, bad.name).?;
                self.reportError(loc, code, "An import's `{s}` is for {s}, not a file of type \"{s}\"", .{ bad.name, option.forWhat(), kind.typeName() });
            },
        }
        return kind;
    }

    fn parseIfOrUnless(self: *Parser, is_unless: bool) ParseError!ast.NodeIndex {
        // Counted here (not only via parseBlock) because `elsif` recurses directly
        try self.enterNesting();
        defer self.ast_depth -= 1;

        const start_tok = self.tok_idx;
        self.advance();
        const condition = try self.parseExpression(.none);
        if (self.tag(0) == .keyword_then) self.advance();
        self.skipIgnored();
        const then_branch = try self.parseBlock(&.{ .keyword_elsif, .keyword_else, .keyword_end });
        var else_branch: ast.NodeIndex = .none;
        if (self.tag(0) == .keyword_elsif) {
            else_branch = try self.parseIfOrUnless(false);
        } else if (self.tag(0) == .keyword_else) {
            self.advance();
            self.skipIgnored();
            else_branch = try self.parseBlock(&.{.keyword_end});
            _ = try self.expect(.keyword_end);
        } else {
            // The file may not end in its body: `if c` and a body with no `end` ran it
            _ = try self.expect(.keyword_end);
        }
        const end_tok = self.tok_idx;
        return self.b.ifStmt(condition, then_branch, else_branch, is_unless, end_tok, start_tok) catch ParseError.OutOfMemory;
    }

    fn parseCaseStatement(self: *Parser) ParseError!ast.NodeIndex {
        try self.enterNesting();
        defer self.ast_depth -= 1;
        const start_tok = try self.expect(.keyword_case);
        var condition: ast.NodeIndex = .none;
        if (self.tag(0) != .newline and self.tag(0) != .semicolon and self.tag(0) != .keyword_when) {
            condition = try self.parseExpression(.none);
        }
        if (self.tag(0) == .keyword_then) self.advance();

        self.skipIgnored();
        const s_len = self.scratch_when_branches.items.len;
        defer self.scratch_when_branches.shrinkRetainingCapacity(s_len);

        while (self.tag(0) == .keyword_when) {
            self.advance();
            // SAFETY: cond_span is unconditionally initialized before use via addNodes below
            var cond_span: ast.Span = undefined;

            const cond_s_len = self.scratch_nodes.items.len;
            defer self.scratch_nodes.shrinkRetainingCapacity(cond_s_len);
            while (self.tag(0) != .newline and self.tag(0) != .semicolon and self.tag(0) != .eof and self.tag(0) != .keyword_then) {
                try self.scratch_nodes.append(self.allocator, try self.parseExpression(.none));
                if (self.tag(0) == .comma) self.advance() else break;
            }
            cond_span = try self.b.addNodes(self.scratch_nodes.items[cond_s_len..]);

            if (self.tag(0) == .keyword_then) self.advance();
            self.skipIgnored();
            const body = try self.parseBlock(&.{ .keyword_when, .keyword_else, .keyword_end });
            try self.scratch_when_branches.append(self.allocator, .{
                .conditions = cond_span,
                .body = body,
            });
        }
        var else_branch: ast.NodeIndex = .none;
        if (self.tag(0) == .keyword_else) {
            self.advance();
            self.skipIgnored();
            else_branch = try self.parseBlock(&.{.keyword_end});
        }
        _ = try self.expect(.keyword_end);
        const branches_span = try self.b.addWhenBranches(self.scratch_when_branches.items[s_len..]);
        return self.b.caseStmt(condition, branches_span, else_branch, start_tok) catch ParseError.OutOfMemory;
    }

    fn parseWhileStatement(self: *Parser) ParseError!ast.NodeIndex {
        try self.enterNesting();
        defer self.ast_depth -= 1;
        const is_until = (self.tag(0) == .keyword_until);
        const start_tok = self.tok_idx;
        self.advance();
        const condition = try self.parseLoopHeader();
        self.skipIgnored();
        const body = try self.parseBlock(&.{.keyword_end});
        _ = try self.expect(.keyword_end);
        return self.b.whileStmt(condition, body, is_until, start_tok) catch ParseError.OutOfMemory;
    }

    /// `for a, *rest in iterable`, a body, then `end`. As in Ruby the loop opens no scope:
    /// its variables are locals of the enclosing body and stay after it. `in` is
    /// contextual, so `in:` still names a keyword argument.
    fn parseForStatement(self: *Parser) ParseError!ast.NodeIndex {
        try self.enterNesting();
        defer self.ast_depth -= 1;
        const start_tok = try self.expect(.keyword_for);
        const s_len = self.scratch_lhs_exprs.items.len;
        defer self.scratch_lhs_exprs.shrinkRetainingCapacity(s_len);
        var has_splat = false;
        while (true) {
            var mod: ?ast.ArgModifier = null;
            if (self.tag(0) == .star) {
                if (has_splat) {
                    self.reportError(self.getLoc(self.tok_idx), .@"invalid-parameter", "A for loop takes at most one *splat variable", .{});
                    return ParseError.UnexpectedToken;
                }
                has_splat = true;
                mod = .splat;
                self.advance();
            }
            const name_tok = try self.expect(.ident);
            try self.scratch_lhs_exprs.append(self.allocator, .{ .name = try self.b.intern(self.tokens.lexeme(self.source, name_tok)), .modifier = mod });
            try self.declareLocal(name_tok);
            if (self.tag(0) != .comma) break;
            self.advance();
        }
        if (self.tag(0) != .ident or !std.mem.eql(u8, self.lexeme(0), "in")) {
            self.reportError(self.getLoc(self.tok_idx), .@"unexpected-token", "Expected 'in' after the loop variables, found {f}", .{self.tokenName(self.tok_idx)});
            return ParseError.UnexpectedToken;
        }
        self.advance();
        const iterable = try self.parseLoopHeader();
        self.skipIgnored();
        const body = try self.parseBlock(&.{.keyword_end});
        _ = try self.expect(.keyword_end);
        const targets = try self.b.addLhsExprs(self.scratch_lhs_exprs.items[s_len..]);
        return self.b.forStmt(targets, iterable, body, start_tok) catch ParseError.OutOfMemory;
    }

    fn parseDefStatement(self: *Parser, is_private: bool) ParseError!ast.NodeIndex {
        try self.enterNesting();
        defer self.ast_depth -= 1;
        const start_tok = if (is_private) self.tok_idx - 1 else self.tok_idx;
        _ = try self.expect(.keyword_def);

        var is_class_method = false;
        // SAFETY: name_idx is unconditionally initialized by the if/else branches below
        var name_idx: u24 = undefined;
        if (self.tag(0) == .keyword_self and self.tag(1) == .dot) {
            is_class_method = true;
            self.advance();
            self.advance();
            if (self.tag(0) != .ident and self.tag(0) != .constant) return ParseError.UnexpectedToken;
            name_idx = self.tok_idx;
            self.advance();
        } else {
            // `<=>` is the one operator a class defines, for Comparable; the others stay the
            // language's (a syntax error, as before)
            if (self.tag(0) != .ident and self.tag(0) != .constant and self.tag(0) != .less_equal_greater) return ParseError.UnexpectedToken;
            name_idx = self.tok_idx;
            self.advance();
        }

        const scope = self.enterScope(.def);
        defer self.leaveScope(scope);
        var params_span: ast.Span = .{ .start = 0, .end = 0 };
        if (self.tag(0) == .l_paren) {
            params_span = try self.parseParenParams();
        } else {
            const outer_list = self.enterParamList();
            defer self.rest_params = outer_list;
            const s_len = self.scratch_params.items.len;
            defer self.scratch_params.shrinkRetainingCapacity(s_len);

            // Added `.equal` to safely break out of parameter parsing if no parens are used
            while (self.tag(0) != .newline and self.tag(0) != .semicolon and self.tag(0) != .eof and self.tag(0) != .comment and self.tag(0) != .equal) {
                try self.scratch_params.append(self.allocator, try self.parseParam());
                if (self.tag(0) == .comma) {
                    self.advance();
                } else break;
            }
            try self.checkParamCount(self.scratch_params.items.len - s_len);
            params_span = try self.b.addParams(self.scratch_params.items[s_len..]);
        }

        self.skipIgnored();

        // --- ENDLESS METHOD HANDLING ---
        if (self.tag(0) == .equal) {
            self.advance(); // consume '='
            self.skipIgnored(); // skip spaces/newlines before the expression

            const expr = try self.parseExprOrMultiAssign();

            const end_tok = self.tok_idx;

            // Secretly wrap the single expression inside a standard block
            const s_len = self.scratch_nodes.items.len;
            defer self.scratch_nodes.shrinkRetainingCapacity(s_len);
            try self.scratch_nodes.append(self.allocator, expr);

            const body_node = self.b.block(.empty, self.scratch_nodes.items[s_len..], end_tok, start_tok) catch return ParseError.OutOfMemory;

            // Return the AST Node immediately without looking for an `end` keyword
            return self.b.defStmt(try self.b.intern(self.tokens.lexeme(self.source, name_idx)), params_span, body_node, is_class_method, end_tok, is_private, start_tok) catch ParseError.OutOfMemory;
        }

        // --- TRADITIONAL MULTI-LINE METHOD ---
        const body_node = try self.parseBlock(&.{ .keyword_rescue, .keyword_ensure, .keyword_end });
        const payload = try self.parseRescueAndEnsure();

        const end_tok = self.tok_idx;
        _ = try self.expect(.keyword_end);

        var final_body = body_node;

        if (payload.rescues.start != payload.rescues.end or payload.ensure_body != .none) {
            final_body = self.b.beginStmt(body_node, payload.rescues, payload.ensure_body, start_tok) catch return ParseError.OutOfMemory;
        }

        return self.b.defStmt(try self.b.intern(self.tokens.lexeme(self.source, name_idx)), params_span, final_body, is_class_method, end_tok, is_private, start_tok) catch ParseError.OutOfMemory;
    }

    fn parseModuleStatement(self: *Parser) ParseError!ast.NodeIndex {
        try self.enterNesting();
        defer self.ast_depth -= 1;
        const start_tok = try self.expect(.keyword_module);
        const name_idx = if (self.tag(0) == .constant or self.tag(0) == .ident) self.tok_idx else return ParseError.UnexpectedToken;
        self.advance();
        self.skipIgnored();

        const scope = self.enterScope(.namespace);
        defer self.leaveScope(scope);
        const body = try self.parseBlock(&.{.keyword_end});

        const end_tok = self.tok_idx;
        _ = try self.expect(.keyword_end);
        return self.b.moduleStmt(try self.b.intern(self.tokens.lexeme(self.source, name_idx)), body, end_tok, start_tok) catch ParseError.OutOfMemory;
    }

    fn parseClassPath(self: *Parser) ParseError!ast.NodeIndex {
        const start_tok = self.tok_idx;
        if (self.tag(0) != .constant and self.tag(0) != .ident) {
            self.reportExpected("a class name");
            return ParseError.UnexpectedToken;
        }
        const s_len = self.scratch_strings.items.len;
        defer self.scratch_strings.shrinkRetainingCapacity(s_len);
        while (self.tag(0) == .constant or self.tag(0) == .ident) {
            try self.scratch_strings.append(self.allocator, try self.b.intern(self.lexeme(0)));
            self.advance();
            if (self.tag(0) == .colon_colon) {
                self.advance();
            } else break;
        }
        if (self.scratch_strings.items.len - s_len == 1) {
            return self.b.createNode(.identifier, start_tok, @backingInt(self.scratch_strings.items[s_len])) catch ParseError.OutOfMemory;
        } else {
            const span = try self.b.addStringLists(self.scratch_strings.items[s_len..]);
            return self.b.namespaceAccess(span, start_tok) catch ParseError.OutOfMemory;
        }
    }

    fn parseClassStatement(self: *Parser) ParseError!ast.NodeIndex {
        try self.enterNesting();
        defer self.ast_depth -= 1;
        const start_tok = try self.expect(.keyword_class);

        // Singleton Class (class << self)
        if (self.tag(0) == .less_less) {
            self.advance();
            const target = try self.parseExpression(.none);
            self.skipIgnored();

            const scope = self.enterScope(.namespace);
            defer self.leaveScope(scope);
            const body = try self.parseBlock(&.{.keyword_end});

            _ = try self.expect(.keyword_end);
            return self.b.singletonClass(target, body, start_tok) catch ParseError.OutOfMemory;
        }

        const name_node = try self.parseClassPath();
        var super_class: ast.NodeIndex = .none;
        if (self.tag(0) == .less) {
            self.advance();
            // Any expression giving a class, as in Ruby: `class Bearing < Data.define(:d, :w)`
            super_class = try self.parseExpression(.none);
        }

        self.skipIgnored();

        const scope = self.enterScope(.namespace);
        defer self.leaveScope(scope);
        const body = try self.parseBlock(&.{.keyword_end});

        const end_tok = self.tok_idx;
        _ = try self.expect(.keyword_end);
        return self.b.classStmt(name_node, super_class, body, end_tok, start_tok) catch ParseError.OutOfMemory;
    }

    fn parseSuper(self: *Parser) ParseError!ast.NodeIndex {
        const start_tok = try self.expect(.keyword_super);
        var implicit_args = false;
        var args_span: ast.Span = try self.b.addNamedArgs(&.{});
        var block_node: ast.NodeIndex = .none;

        if (self.atParenArgs()) {
            args_span = try self.parseParenArgs();
            if (self.atBlock()) block_node = try self.parseBlockClosure();
        } else if (self.isCommandCallStart(false)) {
            if (self.atBlock()) {
                implicit_args = true;
                block_node = try self.parseBlockClosure();
            } else {
                const cmd = try self.parseCommandArgsAndBlock();
                args_span = cmd.args;
                block_node = cmd.block orelse .none;
            }
        } else {
            implicit_args = true;
        }

        return self.b.superCall(args_span, block_node, implicit_args, start_tok) catch ParseError.OutOfMemory;
    }

    fn parseCallOnExpr(self: *Parser, receiver_expr: ast.NodeIndex) ParseError!ast.NodeIndex {
        // This is triggered in the Pratt parser when an expression is followed by a parenthesis.
        // By calling parseCallSuffix, it naturally falls into the `.l_paren` branch and gathers the block.
        const suffix = try self.parseCallSuffix();

        const rec_node = self.b.tree.getNode(receiver_expr) orelse return ParseError.InvalidExpression;
        const rec_main_token = rec_node.main_token;
        const rec_tag = rec_node.tag;
        const rec_data = rec_node.data;

        // If the receiver was just an identifier, we "upgrade" it into a method call.
        // The identifier string becomes the method_name, and the receiver becomes `.none`.
        if (rec_tag == .identifier) {
            const method_name: ast.StringId = @fromBackingInt(rec_data);
            return self.b.methodCall(.none, method_name, suffix.args, suffix.block, false, suffix.end_token, rec_main_token) catch ParseError.OutOfMemory;
        } else {
            // If the receiver is a complex expression (e.g., a lambda or proc being called),
            // it acts as the receiver itself, and we use an empty string for the method name.
            const empty_name = try self.b.intern("");
            return self.b.methodCall(receiver_expr, empty_name, suffix.args, suffix.block, false, suffix.end_token, rec_main_token) catch ParseError.OutOfMemory;
        }
    }

    fn parseCallSuffix(self: *Parser) ParseError!CallSuffix {
        const start_tok = self.tok_idx;
        var args: ast.Span = try self.b.addNamedArgs(&.{});
        var block_node: ast.NodeIndex = .none;
        var end_tok = self.tok_idx;

        if (self.atParenArgs()) {
            args = try self.parseParenArgs();
            end_tok = self.tok_idx;
            if (self.atBlock()) {
                block_node = try self.parseBlockClosure();
                end_tok = self.tok_idx;
            }
        } else if (self.isCommandCallStart(false)) {
            const cmd = try self.parseCommandArgsAndBlock();
            args = cmd.args;
            block_node = cmd.block orelse .none;
            end_tok = self.tok_idx;
        }

        // A call has one block: a `&blk` argument or a literal one, not both or two of either.
        const block_args = self.blockArgCount(args);
        if (block_args > 1 or (block_args == 1 and block_node != .none)) {
            self.reportError(self.getLoc(start_tok), .@"unexpected-block", "a call takes one block: a &block argument or a do/{{ }} block, not both", .{});
        }
        return .{ .args = args, .block = block_node, .end_token = end_tok };
    }

    fn parseMethodCall(self: *Parser, receiver: ast.NodeIndex, is_safe: bool) ParseError!ast.NodeIndex {
        if (self.tag(0) == .dot or self.tag(0) == .ampersand_dot) self.advance();
        const method_idx = try self.expect(.ident);
        const rec_main_token = self.b.tree.getNode(receiver).?.main_token;

        const suffix = try self.parseCallSuffix();

        return self.b.methodCallAt(receiver, try self.b.intern(self.tokens.lexeme(self.source, method_idx)), suffix.args, suffix.block, is_safe, suffix.end_token, rec_main_token, method_idx) catch ParseError.OutOfMemory;
    }

    fn parseIdentifierOrCall(self: *Parser) ParseError!ast.NodeIndex {
        const tok_idx = self.tok_idx;
        const tok_tag = self.tag(0);

        // 1. Validate we are starting with an identifier or constant
        if (tok_tag != .ident and tok_tag != .constant) {
            self.reportError(self.getLoc(tok_idx), .@"unexpected-token", "Expected identifier or constant", .{});
            return ParseError.UnexpectedToken;
        }
        self.advance();

        // 2. Check if this identifier is actually the start of a method call.
        // It's a method call if it's followed by parenthesis args `()` or command-style args `foo x: 1`.
        if (self.atParenArgs() or self.isCommandCallStart(self.isVariable(tok_idx))) {
            // Delegate argument and block extraction to the shared suffix parser
            const suffix = try self.parseCallSuffix();
            const method_name = try self.b.intern(self.tokens.lexeme(self.source, tok_idx));

            return self.b.methodCall(.none, // Implicit receiver (e.g., `cube()` instead of `self.cube()`)
                method_name, suffix.args, suffix.block, false, // Command/Bare calls are never safe-navigation calls
                suffix.end_token, tok_idx) catch ParseError.OutOfMemory;
        }

        // 3. Otherwise, it is just a standalone identifier (local variable or a bare method with no args)
        return self.b.identifierNode(self.tokens.lexeme(self.source, tok_idx), tok_idx) catch ParseError.OutOfMemory;
    }

    pub fn parseProgram(self: *Parser) ParseError!ast.NodeIndex {
        return self.parseBlock(&.{});
    }

    fn isMultipleAssignmentStatement(self: *Parser) bool {
        var temp_idx = self.tok_idx;
        var has_comma = false;
        var expect_ident = true;

        // Hard boundary prevents catastrophic backtracking on massive lines
        while (temp_idx - self.tok_idx < limits.MAX_ARGS) {
            const curr = if (temp_idx < self.tokens.tags.len) self.tokens.tags[temp_idx] else .eof;

            if (curr == .newline or curr == .semicolon or curr == .eof) return false;
            if (isAssignmentOp(curr)) return has_comma;

            if (expect_ident) {
                if (curr == .star) {
                    temp_idx += 1;
                    const next = if (temp_idx < self.tokens.tags.len) self.tokens.tags[temp_idx] else .eof;
                    if (next != .ident and next != .constant) return false;
                } else if (curr != .ident and curr != .constant) {
                    return false;
                }
                expect_ident = false;
            } else {
                if (curr == .comma) {
                    has_comma = true;
                    expect_ident = true;
                } else {
                    return false; // Strictly expect alternating commas
                }
            }
            temp_idx += 1;
        }
        return false;
    }

    fn parseNextStatement(self: *Parser) ParseError!ast.NodeIndex {
        const start_tok = try self.expect(.keyword_next);
        var val: ast.NodeIndex = .none;
        if (!self.isExprListEnd()) {
            val = try self.parseExpressionList();
        }
        return self.b.nextStmt(val, start_tok) catch ParseError.OutOfMemory;
    }

    fn parseReturnStatement(self: *Parser) ParseError!ast.NodeIndex {
        const start_tok = try self.expect(.keyword_return);
        var val: ast.NodeIndex = .none;
        if (!self.isExprListEnd()) {
            val = try self.parseExpressionList();
        }
        return self.b.returnStmt(val, start_tok) catch ParseError.OutOfMemory;
    }

    fn parseBreakStatement(self: *Parser) ParseError!ast.NodeIndex {
        const start_tok = try self.expect(.keyword_break);
        var val: ast.NodeIndex = .none;
        if (!self.isExprListEnd()) {
            val = try self.parseExpressionList();
        }
        return self.b.breakStmt(val, start_tok) catch ParseError.OutOfMemory;
    }

    /// `yield`, `yield(args)` or `yield args`, anywhere an expression may be (`x = yield`,
    /// `yield(2).round`, `ok ? yield : 0`). It becomes a call to the `yield` intrinsic,
    /// which gives it keyword, splat and block-pass arguments.
    fn parseYield(self: *Parser) ParseError!ast.NodeIndex {
        const start_tok = try self.expect(.keyword_yield);
        var suffix: CallSuffix = undefined;
        if (self.isPrefixedArgStart()) {
            const cmd = try self.parseCommandArgsAndBlock();
            suffix = .{ .args = cmd.args, .block = cmd.block orelse .none, .end_token = self.tok_idx };
        } else {
            suffix = try self.parseCallSuffix();
        }
        if (suffix.block != .none or self.blockArgCount(suffix.args) > 0) {
            self.reportError(self.getLoc(start_tok), .@"unexpected-block", "yield calls the method's own block; it can't be given one", .{});
        }
        return self.b.methodCall(.none, try self.b.intern("yield"), suffix.args, suffix.block, false, suffix.end_token, start_tok) catch ParseError.OutOfMemory;
    }

    fn blockArgCount(self: *const Parser, args: ast.Span) usize {
        var count: usize = 0;
        for (self.b.tree.getNamedArgs(args)) |arg| {
            if (arg.modifier == .block) count += 1;
        }
        return count;
    }

    /// `-1`, `*args`, `**opts` or `&blk` with a space before and none after: an argument,
    /// as in Ruby (`yield -1` passes -1, `yield - 1` subtracts), unless it follows a variable.
    /// A line break after it is a space too: `f -` ending its line subtracts the next line
    /// (it was `f(-x)`, so a binary operation broken after its operator changed meaning).
    fn isPrefixedArgStart(self: *const Parser) bool {
        switch (self.tag(0)) {
            .minus, .plus, .star, .star_star, .ampersand => {},
            else => return false,
        }
        return self.spaceBefore(self.tok_idx) and !self.spaceBefore(self.tok_idx + 1) and self.tag(1) != .newline;
    }

    fn parseArgModifier(self: *Parser) ?ast.ArgModifier {
        switch (self.tag(0)) {
            .star => {
                self.advance();
                return .splat;
            },
            .star_star => {
                self.advance();
                return .double_splat;
            },
            .ampersand => {
                self.advance();
                return .block;
            },
            else => return null,
        }
    }

    /// `name:` or `Name:` (a keyword argument or symbol key, like Ruby's `f(X: 1)` and
    /// `{X: 1}`, which name the symbol :X, never the constant X).
    fn atLabel(self: *const Parser) bool {
        return (self.tag(0) == .ident or self.tag(0) == .constant) and self.tag(1) == .colon;
    }

    fn parseNamedArg(self: *Parser) ParseError!ast.NamedArg {
        const mod = self.parseArgModifier();
        var arg_name: ast.StringId = .none;
        if (self.atLabel()) {
            arg_name = try self.b.intern(self.lexeme(0));
            self.advance();
            self.advance();
        }
        const val = try self.parseListItem();
        return .{ .name = arg_name, .value = val, .modifier = mod };
    }

    fn parseParenArgs(self: *Parser) ParseError!ast.Span {
        const outer = self.enterBrackets();
        defer self.leaveBrackets(outer);
        if (self.tag(0) == .l_paren) {
            self.advance();
            const s_len = self.scratch_named_args.items.len;
            defer self.scratch_named_args.shrinkRetainingCapacity(s_len);
            const elements = try self.parseCommaSeparated(ast.NamedArg, &self.scratch_named_args, parseNamedArg, .r_paren);
            _ = try self.expect(.r_paren);
            return try self.b.addNamedArgs(elements);
        }
        return try self.b.addNamedArgs(&.{});
    }

    /// Like Ruby, reject `@x`, `@@x` and `$x` as formal parameters. Reads of such a
    /// name resolve by its sigil, never to the parameter, and a destructured block
    /// parameter `|(@x, y)|` would silently assign the receiver's field. The name
    /// is still consumed, so the rest of the signature parses without follow-on errors.
    fn expectParamName(self: *Parser) ParseError!u24 {
        if (self.tag(0) != .ident) {
            self.reportExpected("a parameter name");
            return ParseError.UnexpectedToken;
        }
        const name_tok = self.tok_idx;
        self.advance();
        const name = self.tokens.lexeme(self.source, name_tok);
        const kind: ?[]const u8 = switch (identifier.kindOf(name)) {
            .class_var => "a class variable",
            .instance_var => "an instance variable",
            .global => "a global variable",
            .local, .constant => null, // a constant isn't an `ident`
        };
        if (kind) |k| self.reportError(self.getLoc(name_tok), .@"invalid-parameter", "A parameter cannot be {s}: '{s}'", .{ k, name });
        return name_tok;
    }

    /// A parameter of a def, a lambda or (`in_block_params`) a block, which may also be a
    /// destructured one in parentheses and can't take a block. Block parameters were parsed
    /// apart, as expressions (an assignment for a default, a one-entry map for a keyword), and
    /// the compiler turned them back into parameters, the walker and the resolver missing
    /// what they held.
    fn parseParam(self: *Parser) ParseError!ast.Param {
        const mod_tok = self.tok_idx;
        if (self.in_block_params) switch (self.tag(0)) {
            .l_paren => return self.parseParamPattern(),
            .ampersand => {
                self.reportError(self.getLoc(self.tok_idx), .@"invalid-parameter", "A block parameter cannot take a block ('&'); pass it as a normal argument instead", .{});
                return ParseError.UnexpectedToken;
            },
            else => {},
        };
        const mod = self.parseArgModifier(); // Automatically handles *, **, and &
        self.noteRestParam(mod, mod_tok);

        const name_tok = try self.expectParamName();
        const name_id = try self.b.intern(self.tokens.lexeme(self.source, name_tok));

        var default_val: ast.NodeIndex = .none;
        var is_keyword = false;

        if (self.tag(0) == .colon) {
            if (mod != null) return ParseError.InvalidExpression;
            is_keyword = true;
            self.advance();
            // In KupCAD, `x: 10` assigns 10 as the default.
            if (self.tag(0) != .comma and self.tag(0) != .r_paren and self.tag(0) != .pipe) {
                default_val = try self.parseExpression(.none);
            }
        } else if (self.tag(0) == .equal) {
            if (mod != null) return ParseError.InvalidExpression;
            self.advance();
            default_val = try self.parseExpression(.none);
        }
        // After its own default and before the next parameter's, as in Ruby.
        try self.declareLocal(name_tok);

        return .{
            .name = name_id,
            .default_value = default_val,
            .modifier = mod,
            .is_keyword = is_keyword,
            .name_token = name_tok,
        };
    }

    /// `(a, *rest, (b, c))`, a block parameter that takes an array apart: a parameter of no
    /// name whose pattern is its elements'.
    fn parseParamPattern(self: *Parser) ParseError!ast.Param {
        const open_tok = try self.expect(.l_paren);
        // An array's names: a splat here is the group's, not the block's
        const outer_list = self.enterParamList();
        defer self.rest_params = outer_list;
        const s_len = self.scratch_params.items.len;
        defer self.scratch_params.shrinkRetainingCapacity(s_len);
        const elements = try self.parseCommaSeparated(ast.Param, &self.scratch_params, parseParam, .r_paren);
        self.checkDestructuredParams(elements);
        _ = try self.expect(.r_paren);
        return .{ .name = .none, .name_token = open_tok, .pattern = try self.b.addParams(elements) };
    }

    /// Parameters occupy u8 frame slots and arity is a u8, so reject oversized
    /// signatures here with a diagnostic instead of overflowing in the compiler.
    fn checkParamCount(self: *Parser, count: usize) ParseError!void {
        if (count > limits.MAX_ARGS) {
            self.reportError(self.getLoc(self.tok_idx), .@"too-many-parameters", "Too many parameters ({d}); the maximum is {d}", .{ count, limits.MAX_ARGS });
            return ParseError.InvalidExpression;
        }
    }

    fn parseParenParams(self: *Parser) ParseError!ast.Span {
        if (self.tag(0) == .l_paren) {
            self.advance();
            const outer_list = self.enterParamList();
            defer self.rest_params = outer_list;
            const s_len = self.scratch_params.items.len;
            defer self.scratch_params.shrinkRetainingCapacity(s_len);
            const elements = try self.parseCommaSeparated(ast.Param, &self.scratch_params, parseParam, .r_paren);
            _ = try self.expect(.r_paren);
            try self.checkParamCount(elements.len);
            return try self.b.addParams(elements);
        }
        return try self.b.addParams(&.{});
    }

    fn parseArrayElement(self: *Parser) ParseError!ast.NodeIndex {
        if (self.tag(0) == .star) {
            const star_tok = self.tok_idx;
            self.advance();
            const inner = try self.parseExpression(.none);
            return self.b.splatExpr(inner, star_tok) catch ParseError.OutOfMemory;
        } else {
            return self.parseListItem();
        }
    }

    /// One item of a comma-separated list (see `in_list_item`).
    fn parseListItem(self: *Parser) ParseError!ast.NodeIndex {
        const outer = self.in_list_item;
        self.in_list_item = true;
        defer self.in_list_item = outer;
        return self.parseExpression(.none);
    }

    fn parseHashEntry(self: *Parser) ParseError!ast.HashEntry {
        if (self.tag(0) == .star_star) {
            const star_tok = self.tok_idx;
            self.advance();
            const inner = try self.parseExpression(.none);
            const double_splat = self.b.doubleSplatExpr(inner, star_tok) catch return ParseError.OutOfMemory;
            return .{ .key = double_splat, .value = double_splat };
        } else {
            // SAFETY: key is unconditionally initialized by the if/else branches below
            var key: ast.NodeIndex = undefined;
            if (self.atLabel()) {
                const key_tok = self.tok_idx;
                self.advance();
                self.advance();
                key = try self.b.symbolNode(self.tokens.lexeme(self.source, key_tok), key_tok);
                // `{width:}` is shorthand for `{width: width}` (and `{W:}` for `{W: W}`).
                if (self.tag(0) == .comma or self.tag(0) == .r_brace) {
                    const val = try self.b.identifierNode(self.tokens.lexeme(self.source, key_tok), key_tok);
                    return .{ .key = key, .value = val };
                }
            } else {
                key = try self.parseExpression(.none);
                if (self.tag(0) == .colon or self.tag(0) == .arrow) {
                    self.advance();
                } else return ParseError.UnexpectedToken;
            }
            return .{ .key = key, .value = try self.parseListItem() };
        }
    }

    fn isExprListEnd(self: *Parser) bool {
        switch (self.tag(0)) {
            .newline, .semicolon, .eof, .keyword_end, .keyword_unless, .keyword_if, .keyword_while, .keyword_until, .r_brace, .r_bracket, .r_paren => return true,
            else => return false,
        }
    }

    pub fn parseExpression(self: *Parser, precedence: Precedence) ParseError!ast.NodeIndex {
        const entry_depth = self.ast_depth;
        try self.enterNesting();
        // The infix loop below also bumps the depth, so restore to the entry value
        defer self.ast_depth = entry_depth;

        self.skipIgnored();
        const start_tok = self.tok_idx;
        const start_tag = self.tag(0);
        var left: ast.NodeIndex = .none;

        switch (start_tag) {
            .number => {
                const literal = self.tokens.lexeme(self.source, start_tok);
                if (ast.parseNumberLiteral(literal) == null) {
                    self.reportError(self.getLoc(start_tok), .@"invalid-number", "Invalid number '{s}': malformed, or beyond the largest number (1.8e308)", .{literal});
                }
                self.advance();
                left = try self.b.number(literal, start_tok);
            },
            .string => {
                const str_tok = self.tok_idx;
                const raw_lexeme = self.tokens.lexeme(self.source, str_tok);
                self.advance();
                self.skipComments();

                left = try self.quotedNode(.string, raw_lexeme, str_tok);
            },
            .heredoc => {
                const str_tok = self.tok_idx;
                self.advance();
                self.skipComments();
                left = try self.heredocNode(str_tok);
            },
            .raw_string => {
                const str_tok = self.tok_idx;
                const raw_lexeme = self.tokens.lexeme(self.source, str_tok);
                self.advance();
                self.skipComments();
                // The delimiter is the byte before the text: the quote, or %q's bracket.
                left = try self.b.quotedNodeRaw(.string, raw_lexeme, str_tok, self.source[self.tokens.starts[str_tok] - 1]);
            },
            .symbol => {
                self.advance();
                left = try self.b.symbolNode(self.tokens.lexeme(self.source, start_tok), start_tok);
            },
            .quoted_symbol => {
                self.advance();
                left = try self.quotedNode(.symbol, self.tokens.lexeme(self.source, start_tok), start_tok);
            },
            .raw_symbol => {
                self.advance();
                left = try self.b.quotedNodeRaw(.symbol, self.tokens.lexeme(self.source, start_tok), start_tok, '\'');
            },
            .string_start, .symbol_start => left = try self.parseInterpolatedString(),
            .keyword_true => {
                self.advance();
                left = try self.b.booleanNode(true, start_tok);
            },
            .keyword_false => {
                self.advance();
                left = try self.b.booleanNode(false, start_tok);
            },
            .keyword_nil => {
                self.advance();
                left = self.b.nilNode(start_tok) catch return ParseError.OutOfMemory;
            },
            .keyword_self => {
                self.advance();
                left = self.b.selfExprNode(start_tok) catch return ParseError.OutOfMemory;
            },
            .keyword_super => left = try self.parseSuper(),
            .minus_greater => left = try self.parseLambda(),
            .keyword_yield => left = try self.parseYield(),
            .colon_colon => left = try self.parseTopLevelScopeResolution(),
            .ident, .constant => left = try self.parseIdentifierOrCall(),
            .l_paren => left = try self.parseGroupedExpression(),
            .l_bracket => left = try self.parseArrayLiteral(),
            .l_brace => left = try self.parseHashLiteral(),
            .plus, .minus, .bang, .keyword_not, .tilde => left = try self.parseUnary(),
            .keyword_if => left = try self.parseIfOrUnless(false),
            .keyword_unless => left = try self.parseIfOrUnless(true),
            .keyword_while, .keyword_until => left = try self.parseWhileStatement(),
            .keyword_for => left = try self.parseForStatement(),
            .keyword_begin => left = try self.parseBeginStatement(),
            .keyword_case => left = try self.parseCaseStatement(),
            .percent_w, .percent_i => left = try self.parsePercentArray(start_tag),
            else => {
                if (isLexError(start_tag)) {
                    self.reportLexError(start_tok);
                } else {
                    self.reportError(self.getLoc(start_tok), .@"invalid-expression", "Invalid expression starting with '{s}'", .{self.lexeme(0)});
                }
                left = try self.b.invalidNode(start_tok);
            },
        }

        while (true) {
            const t = self.tag(0);
            if (t == .newline or t == .semicolon or t == .comment) {
                if (!self.skipNewlinesIfChainedCall()) {
                    break; // Standard statement terminator, stop parsing the expression
                }
            }

            self.skipComments();
            if (@backingInt(precedence) >= @backingInt(self.getInfixPrecedence(self.tag(0)))) break;

            // Left-associative chains (`a + b + c`, `a.b.c`) are built by this loop
            // without recursing, yet each iteration nests `left` one level deeper.
            // Count every link so the resulting tree stays within MAX_AST_DEPTH.
            try self.enterNesting();

            // Every infix token has a precedence, and the precedence says how it parses
            left = switch (self.getInfixPrecedence(self.tag(0))) {
                .none, .unary => unreachable, // ended the loop above; no infix token is unary
                .assignment => try self.parseAssignmentExpr(left),
                .rescue_mod => try self.parseRescueModifierExpr(left),
                .ternary => try self.parseTernary(left),
                .call => switch (self.tag(0)) {
                    .dot => try self.parseMethodCall(left, false),
                    .ampersand_dot => try self.parseMethodCall(left, true),
                    .colon_colon => try self.parseScopeResolution(left),
                    .l_bracket => try self.parseIndexAccess(left),
                    .l_paren => try self.parseCallOnExpr(left),
                    else => unreachable, // getInfixPrecedence's `.call` tokens
                },
                else => try self.parseBinary(left), // an operator and the range, `..` and `...`
            };
        }

        return left;
    }

    fn parseExpressionList(self: *Parser) ParseError!ast.NodeIndex {
        const first = try self.parseExpression(.none);
        if (self.tag(0) == .comma) {
            const first_node_main_token = self.b.tree.getNode(first).?.main_token;
            const s_len = self.scratch_nodes.items.len;
            defer self.scratch_nodes.shrinkRetainingCapacity(s_len);
            try self.scratch_nodes.append(self.allocator, first);
            while (self.tag(0) == .comma) {
                self.advance();
                try self.scratch_nodes.append(self.allocator, try self.parseExpression(.none));
            }
            const span = try self.b.addNodes(self.scratch_nodes.items[s_len..]);
            const end_tok = self.tok_idx;
            return self.b.arrayLiteral(span, end_tok, first_node_main_token) catch ParseError.OutOfMemory;
        }
        return first;
    }

    /// `"a#{x}b"`, or the symbol `:"a#{x}b"`, from its first piece's token.
    fn parseInterpolatedString(self: *Parser) ParseError!ast.NodeIndex {
        const start_tok = self.tok_idx;
        const node_tag: ast.Tag = if (self.tag(0) == .symbol_start) .interpolated_symbol else .interpolated_string;
        const s_len = self.scratch_nodes.items.len;
        defer self.scratch_nodes.shrinkRetainingCapacity(s_len);

        const raw_start = self.lexeme(0);
        try self.scratch_nodes.append(self.allocator, try self.quotedNode(.string, raw_start, start_tok));
        self.advance();

        while (true) {
            self.skipIgnored();

            if (isLexError(self.tag(0))) {
                self.reportLexError(self.tok_idx);
                try self.scratch_nodes.append(self.allocator, try self.b.invalidNode(self.tok_idx));
                self.advance();
                break;
            }

            if (self.tag(0) != .string_mid and self.tag(0) != .string_end) {
                const expr = try self.parseExpression(.none);
                try self.scratch_nodes.append(self.allocator, expr);
            }

            self.skipIgnored();

            if (self.tag(0) == .string_end or self.tag(0) == .string_mid) {
                const raw_part = self.lexeme(0);
                try self.scratch_nodes.append(self.allocator, try self.quotedNode(.string, raw_part, self.tok_idx));
                const is_end = (self.tag(0) == .string_end);
                self.advance();
                if (is_end) break;
            } else if (isLexError(self.tag(0))) {
                continue; // reported at the top: the string's rest never closes, say
            } else {
                return ParseError.UnexpectedToken;
            }
        }

        const span = try self.b.addNodes(self.scratch_nodes.items[s_len..]);
        return self.b.interpolated(node_tag, span, start_tok) catch ParseError.OutOfMemory;
    }

    fn parsePercentArray(self: *Parser, t: Tag) ParseError!ast.NodeIndex {
        const tok_idx = self.tok_idx;
        const lexeme_str = self.lexeme(0);
        self.advance();
        const inner = lexeme_str[3 .. lexeme_str.len - 1];
        var iter = std.mem.tokenizeAny(u8, inner, " \t\r\n");
        const s_len = self.scratch_nodes.items.len;
        defer self.scratch_nodes.shrinkRetainingCapacity(s_len);
        while (iter.next()) |word| {
            const interned = try self.b.intern(word);
            if (t == .percent_w) {
                try self.scratch_nodes.append(self.allocator, try self.b.createNode(.string, tok_idx, @backingInt(interned)));
            } else {
                try self.scratch_nodes.append(self.allocator, try self.b.createNode(.symbol, tok_idx, @backingInt(interned)));
            }
        }
        const span = try self.b.addNodes(self.scratch_nodes.items[s_len..]);
        const end_tok = self.tok_idx;
        return self.b.arrayLiteral(span, end_tok, tok_idx) catch ParseError.OutOfMemory;
    }

    fn parseRescueAndEnsure(self: *Parser) ParseError!RescueEnsurePayload {
        const s_len = self.scratch_rescue_clauses.items.len;
        defer self.scratch_rescue_clauses.shrinkRetainingCapacity(s_len);
        while (self.tag(0) == .keyword_rescue) {
            self.advance();
            var variable: ast.StringId = .none;
            var errors_span: ast.Span = .{ .start = 0, .end = 0 };
            if (self.tag(0) == .constant or self.tag(0) == .ident) {
                const str_s_len = self.scratch_strings.items.len;
                defer self.scratch_strings.shrinkRetainingCapacity(str_s_len);
                // `rescue Parts::MyError => e`: a scoped class name, as written
                while (self.tag(0) == .constant or self.tag(0) == .ident) {
                    try self.scratch_strings.append(self.allocator, try self.parseScopedName());
                    if (self.tag(0) == .comma) self.advance() else break;
                }
                errors_span = try self.b.addStringLists(self.scratch_strings.items[str_s_len..]);
            }
            if (self.tag(0) == .arrow) {
                self.advance();
                if (self.tag(0) == .ident) {
                    variable = try self.b.intern(self.lexeme(0));
                    try self.declareLocal(self.tok_idx);
                    self.advance();
                } else {
                    // Anything else used to be dropped silently, and the parser then read it as
                    // the first statement of the rescue body. Report it and skip just that token,
                    // so the rest of the clause still parses (one error, no cascade).
                    if (self.tag(0) == .constant) {
                        self.reportError(self.getLoc(self.tok_idx), .@"unexpected-token", "'{s}' is a constant; bind the error to a variable, e.g. `rescue => e`", .{self.lexeme(0)});
                    } else {
                        self.reportError(self.getLoc(self.tok_idx), .@"unexpected-token", "Expected a variable name after '=>' in rescue, found {f}", .{self.tokenName(self.tok_idx)});
                    }
                    if (self.tag(0) != .newline and self.tag(0) != .eof) self.advance();
                }
            }
            self.skipIgnored();
            const rescue_body = try self.parseBlock(&.{ .keyword_rescue, .keyword_ensure, .keyword_end });
            try self.scratch_rescue_clauses.append(self.allocator, .{
                .errors = errors_span,
                .variable = variable,
                .body = rescue_body,
            });
        }
        var ensure_body: ast.NodeIndex = .none;
        if (self.tag(0) == .keyword_ensure) {
            self.advance();
            self.skipIgnored();
            ensure_body = try self.parseBlock(&.{.keyword_end});
        }
        return .{
            .rescues = try self.b.addRescueClauses(self.scratch_rescue_clauses.items[s_len..]),
            .ensure_body = ensure_body,
        };
    }

    fn parseRescueModifierExpr(self: *Parser, left: ast.NodeIndex) ParseError!ast.NodeIndex {
        self.advance();
        const left_main_token = self.b.tree.getNode(left).?.main_token;
        const rescue_expr = try self.parseExpression(self.getInfixPrecedence(.keyword_rescue));
        return self.b.rescueModifier(left, rescue_expr, left_main_token) catch ParseError.OutOfMemory;
    }

    /// `Name` or `Mod::Inner::Name` at the current token, interned as written (`::`
    /// included), so the compiler resolves it like any constant.
    fn parseScopedName(self: *Parser) ParseError!ast.StringId {
        const path_start_tok = self.tok_idx;
        if (self.tag(0) != .ident and self.tag(0) != .constant) return ParseError.UnexpectedToken;
        self.advance();
        while (self.tag(0) == .colon_colon) {
            self.advance();
            if (self.tag(0) != .constant and self.tag(0) != .ident) return ParseError.UnexpectedToken;
            self.advance();
        }
        const p_start = self.tokens.starts[path_start_tok];
        const prev_tok = self.tok_idx - 1;
        const p_end = self.tokens.starts[prev_tok] + self.tokens.lengths[prev_tok];
        return self.b.intern(self.source[p_start..p_end]);
    }

    /// `::A`, the top-level A: a namespace path of one name, the only way to make one
    /// (`A::B` has two or more), which the formatter relies on to print the `::`.
    fn parseTopLevelScopeResolution(self: *Parser) ParseError!ast.NodeIndex {
        const tok_idx = try self.expect(.colon_colon);
        const right_idx = if (self.tag(0) == .constant or self.tag(0) == .ident) self.tok_idx else return ParseError.UnexpectedToken;
        self.advance();
        const s_len = self.scratch_strings.items.len;
        defer self.scratch_strings.shrinkRetainingCapacity(s_len);
        try self.scratch_strings.append(self.allocator, try self.b.intern(self.tokens.lexeme(self.source, right_idx)));
        const span = try self.b.addStringLists(self.scratch_strings.items[s_len..]);
        return self.b.namespaceAccess(span, tok_idx) catch ParseError.OutOfMemory;
    }

    /// Whether the token after a name starts the call's first argument. `callee_is_variable`
    /// makes `x -1` and `x [0]` arithmetic and indexing; a method name takes them as arguments.
    fn isCommandCallStart(self: *Parser, callee_is_variable: bool) bool {
        const t = self.tag(0);
        // The `|` closing a block's parameters: `|a, b = x|` was the call `x(|...)`
        if (t == .pipe and self.in_block_params) return false;
        switch (t) {
            // Clause keywords end an expression, so `when Integer then x` is not a call `Integer(then x)`.
            // `=>` starts no argument either: `{ k => 1 }` is a key, not a call `k(=> 1)`.
            .newline, .semicolon, .eof, .comment, .r_paren, .r_brace, .r_bracket, .comma, .colon, .arrow, .string_mid, .string_end, .keyword_rescue, .keyword_else, .keyword_elsif, .keyword_when, .keyword_then, .keyword_ensure, .keyword_end, .keyword_if, .keyword_unless, .keyword_while, .keyword_until => return false,
            .keyword_do => return !self.in_loop_header and !self.in_command_args,
            .l_brace => return true,
            else => {
                if (isAssignmentOp(t)) return false;
                // `puts (x).y`: a spaced parenthesis groups the first argument.
                if (t == .l_paren) return self.spaceBefore(self.tok_idx);
                // `extrude [0, 0, 10]` passes an array; `points [0]` indexes a variable.
                if (t == .l_bracket) return !callee_is_variable and self.spaceBefore(self.tok_idx);
                if (self.isPrefixedArgStart()) return !callee_is_variable;
                return @backingInt(self.getInfixPrecedence(t)) == 0;
            },
        }
    }

    fn parseCommandArgsAndBlock(self: *Parser) ParseError!struct { args: ast.Span, block: ?ast.NodeIndex } {
        const s_len = self.scratch_named_args.items.len;
        defer self.scratch_named_args.shrinkRetainingCapacity(s_len);
        const outer_args = self.in_command_args;
        self.in_command_args = true;
        defer self.in_command_args = outer_args;
        while (self.tag(0) != .newline and self.tag(0) != .semicolon and self.tag(0) != .eof and self.tag(0) != .keyword_do and self.tag(0) != .l_brace and self.tag(0) != .r_paren and self.tag(0) != .r_bracket and self.tag(0) != .r_brace and self.tag(0) != .keyword_if and self.tag(0) != .keyword_unless and self.tag(0) != .keyword_while and self.tag(0) != .keyword_until) {
            try self.scratch_named_args.append(self.allocator, try self.parseNamedArg());
            if (self.tag(0) == .comma) {
                self.advance();
                self.skipIgnored();
            } else break;
        }
        const args_span = try self.b.addNamedArgs(self.scratch_named_args.items[s_len..]);
        var block_node: ?ast.NodeIndex = null;
        // The arguments are over: a `do` here is this call's, unless it is itself an argument
        // of a paren-less call, whose `do` it then is
        self.in_command_args = outer_args;
        if (self.atBlock()) {
            block_node = try self.parseBlockClosure();
        }
        return .{ .args = args_span, .block = block_node };
    }

    fn parseGroupedExpression(self: *Parser) ParseError!ast.NodeIndex {
        const outer = self.enterBrackets();
        defer self.leaveBrackets(outer);
        const start_tok = try self.expect(.l_paren);
        self.skipIgnored(); // Allow newlines immediately after '('

        if (self.tag(0) == .r_paren) {
            self.advance();
            return self.b.nilNode(start_tok) catch ParseError.OutOfMemory;
        }

        const expr = try self.parseExpression(.none);
        self.skipIgnored(); // Allow newlines immediately before ')'
        if (self.tag(0) == .comma) {
            // Usually `name (a, b)`: the space makes the parentheses a group, not the argument list.
            self.reportError(self.getLoc(self.tok_idx), .@"spaced-parentheses", "Parentheses with a space before them hold one value; to pass several arguments, write '(' right after the method name: name(a, b)", .{});
            return ParseError.UnexpectedToken;
        }
        _ = try self.expect(.r_paren);
        self.b.markGrouped(expr) catch return ParseError.OutOfMemory;
        return expr;
    }

    fn parseUnary(self: *Parser) ParseError!ast.NodeIndex {
        const tok_idx = self.tok_idx;
        const t = self.tag(0);
        self.advance();
        const op: ast.UnaryOp = switch (t) {
            .minus => .negate,
            .plus => .positive,
            .tilde => .bitwise_not,
            else => .not,
        };
        // `-2.abs` is (-2).abs, as in Ruby: a minus written against a number makes a negative
        // literal, and method calls apply to it (it was -(2.abs), so `-1.negative?` negated a
        // boolean). Only `**` binds tighter: `-2 ** 2` is -(2 ** 2), -4, in Ruby too.
        if (t == .minus and self.tag(0) == .number and !self.spaceBefore(self.tok_idx)) {
            var literal = try self.parseExpression(.call);
            if (self.tag(0) == .star_star) literal = try self.parseBinary(literal);
            return self.b.unary(.negate, literal, tok_idx) catch ParseError.OutOfMemory;
        }
        return self.b.unary(op, try self.parseExpression(.unary), tok_idx) catch ParseError.OutOfMemory;
    }

    fn parseScopeResolution(self: *Parser, left: ast.NodeIndex) ParseError!ast.NodeIndex {
        _ = try self.expect(.colon_colon);
        const right_idx = if (self.tag(0) == .constant or self.tag(0) == .ident) self.tok_idx else return ParseError.UnexpectedToken;
        self.advance();
        const left_node = self.b.tree.getNode(left) orelse return ParseError.InvalidExpression;
        const left_tag = left_node.tag;
        const left_data = left_node.data;
        const left_main_token = left_node.main_token;
        if (left_tag == .namespace_access) {
            const s_len = self.scratch_strings.items.len;
            defer self.scratch_strings.shrinkRetainingCapacity(s_len);
            const span = self.b.tree.nodeSpan(left_node);
            try self.scratch_strings.appendSlice(self.allocator, self.b.tree.getStringLists(span));
            try self.scratch_strings.append(self.allocator, try self.b.intern(self.tokens.lexeme(self.source, right_idx)));
            const new_span = try self.b.addStringLists(self.scratch_strings.items[s_len..]);
            return self.b.namespaceAccess(new_span, left_main_token) catch ParseError.OutOfMemory;
        } else if (left_tag == .identifier) {
            const s_len = self.scratch_strings.items.len;
            defer self.scratch_strings.shrinkRetainingCapacity(s_len);
            try self.scratch_strings.append(self.allocator, @as(ast.StringId, @fromBackingInt(left_data)));
            try self.scratch_strings.append(self.allocator, try self.b.intern(self.tokens.lexeme(self.source, right_idx)));
            const new_span = try self.b.addStringLists(self.scratch_strings.items[s_len..]);
            return self.b.namespaceAccess(new_span, left_main_token) catch ParseError.OutOfMemory;
        } else {
            return ParseError.InvalidExpression;
        }
    }

    fn parseArrayLiteral(self: *Parser) ParseError!ast.NodeIndex {
        const outer = self.enterBrackets();
        defer self.leaveBrackets(outer);
        const start_tok = try self.expect(.l_bracket);
        const s_len = self.scratch_nodes.items.len;
        defer self.scratch_nodes.shrinkRetainingCapacity(s_len);
        const elements = try self.parseCommaSeparated(ast.NodeIndex, &self.scratch_nodes, parseArrayElement, .r_bracket);
        const end_tok = self.tok_idx;
        _ = try self.expect(.r_bracket);
        const span = try self.b.addNodes(elements);
        return self.b.arrayLiteral(span, end_tok, start_tok) catch ParseError.OutOfMemory;
    }

    fn parseHashLiteral(self: *Parser) ParseError!ast.NodeIndex {
        const outer = self.enterBrackets();
        defer self.leaveBrackets(outer);
        const start_tok = try self.expect(.l_brace);
        const s_len = self.scratch_hash_entries.items.len;
        defer self.scratch_hash_entries.shrinkRetainingCapacity(s_len);
        const entries = try self.parseCommaSeparated(ast.HashEntry, &self.scratch_hash_entries, parseHashEntry, .r_brace);
        const end_tok = self.tok_idx;
        _ = try self.expect(.r_brace);
        const span = try self.b.addHashEntries(entries);
        return self.b.hashLiteral(span, end_tok, start_tok) catch ParseError.OutOfMemory;
    }

    /// Reports what a parameter in parentheses (`|(a, *rest)|`) can't be, as Ruby refuses it:
    /// its names are an array's elements, which have no defaults and no keywords (a second
    /// splat is noteRestParam's). The compiler took them for a fault of its own.
    fn checkDestructuredParams(self: *Parser, params: []const ast.Param) void {
        for (params) |param| {
            const loc = self.getLoc(@intCast(param.name_token));
            if (param.is_keyword) {
                self.reportError(loc, .@"invalid-parameter", "A parameter in parentheses cannot be a keyword", .{});
            } else if (param.default_value != .none) {
                self.reportError(loc, .@"invalid-parameter", "A parameter in parentheses cannot have a default value", .{});
            } else if (param.modifier == .double_splat) {
                self.reportError(loc, .@"invalid-parameter", "A parameter in parentheses cannot take keywords ('**')", .{});
            }
        }
    }

    /// Starts a parameter list, which has taken no rest parameter yet; gives the enclosing
    /// list's (a lambda's list in a default is inside a method's), for the caller to put back.
    fn enterParamList(self: *Parser) RestParams {
        defer self.rest_params = .{};
        return self.rest_params;
    }

    /// Notes the parameter of `mod` (`*`, `**` or `&`) at `tok`, and reports the list's second
    /// of a kind, as Ruby refuses it.
    fn noteRestParam(self: *Parser, mod: ?ast.ArgModifier, tok: u24) void {
        const seen, const what = switch (mod orelse return) {
            .splat => .{ &self.rest_params.splat, "splat ('*')" },
            .double_splat => .{ &self.rest_params.double_splat, "double splat ('**')" },
            .block => .{ &self.rest_params.block, "block ('&')" },
        };
        if (seen.*) self.reportError(self.getLoc(tok), .@"invalid-parameter", "Parameters can take one {s}, not two", .{what});
        seen.* = true;
    }

    fn getInfixPrecedence(self: *const Parser, t: Tag) Precedence {
        if (self.in_block_params and t == .pipe) return .none;
        if (self.in_command_args and t == .keyword_rescue) return .none;
        if (tagToBinaryOp(t)) |op| return binaryPrecedence(op);

        if (isAssignmentOp(t)) return .assignment;
        return switch (t) {
            .keyword_rescue => .rescue_mod,
            .question => .ternary,
            .dot_dot, .dot_dot_dot => .range,
            .dot, .ampersand_dot, .l_paren, .l_bracket, .colon_colon => .call,
            else => .none,
        };
    }

    fn tagToBinaryOp(t: Tag) ?ast.BinaryOp {
        return switch (t) {
            .plus => .add,
            .minus => .subtract,
            .star => .multiply,
            .slash => .divide,
            .percent => .modulo,
            .star_star => .exponent,
            .equal_equal => .equal,
            .bang_equal => .not_equal,
            .less => .less,
            .less_equal => .less_equal,
            .less_less => .shift_left,
            .greater => .greater,
            .greater_equal => .greater_equal,
            .greater_greater => .shift_right,
            .and_and, .keyword_and => .logical_and,
            .or_or, .keyword_or => .logical_or,
            .ampersand => .bitwise_and,
            .pipe => .bitwise_or,
            .caret => .bitwise_xor,
            .less_equal_greater => .spaceship,
            else => null,
        };
    }
};
