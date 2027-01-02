//! Lint settings, the "lint" section of `.kupcad.json`: each rule by its id, at the level
//! it reports at (`"lint": { "unused-variable": "off", "self-subtraction": "error" }`).

pub const Level = enum {
    off,
    info,
    warning,
    @"error",
};

/// One field per rule, named by its id (Linter checks the two lists match).
pub const Config = struct {
    @"nonpositive-size": Level = .warning,
    @"unused-variable": Level = .warning,
    @"unreachable-code": Level = .warning,
    @"self-subtraction": Level = .warning,
    @"param-order": Level = .warning,
    @"unused-param": Level = .warning,
    @"doc-comment": Level = .warning,
    /// A certain ArgumentError when the script runs, so an error before it does.
    @"unknown-keyword": Level = .@"error",
    @"segments-as-sides": Level = .warning,
    @"brep-unsupported": Level = .warning,
    /// A certain NoMethodError or TypeError when the script runs, so an error before it does.
    @"shape-mismatch": Level = .@"error",
    /// A suggestion: the call works, and is the way for a path decided as the script runs.
    @"prefer-import": Level = .info,
    /// A suggestion: the script is right, and slow only once the loop is long.
    @"string-append-in-loop": Level = .info,
    @"array-append-in-loop": Level = .info,
};
