//! Debug sessions written down, for the process tests to replay against the built kupcad and
//! the fuzzer to begin from: a line `> ` is a message of the client's, a line `< ` what the
//! next message of the adapter's holds, those before it passed over. `$DIR` is the project's
//! folder, in which FILES are.

pub const File = struct { path: []const u8, text: []const u8 };

pub const FILES = [_]File{
    .{ .path = "main.kup", .text =
    \\import { twice } from "./lib.kup"
    \\width = param(:width, default: 10)
    \\sizes = [1, 2].map { |x| twice(x) + width }
    \\puts(sizes)
    \\part = cube(2)
    \\part
    \\
    },
    .{ .path = "lib.kup", .text =
    \\def twice(n)
    \\  r = n * 2
    \\  r
    \\end
    \\export { twice }
    \\
    },
    .{ .path = "endless.kup", .text =
    \\i = 0
    \\while true
    \\  i += 1
    \\end
    \\
    },
};

/// Launch, breakpoints in two files, steps, variables, an expression, to the script's end.
pub const WHOLE =
    \\> {"seq":1,"type":"request","command":"initialize","arguments":{"adapterID":"kupcad","linesStartAt1":true}}
    \\< "supportsConfigurationDoneRequest":true
    \\> {"seq":2,"type":"request","command":"launch","arguments":{"program":"$DIR/main.kup","params":{"width":20}}}
    \\< "event":"initialized"
    \\> {"seq":3,"type":"request","command":"setBreakpoints","arguments":{"source":{"path":"$DIR/lib.kup"},"breakpoints":[{"line":2}]}}
    \\< "id":1,"verified":false
    \\> {"seq":4,"type":"request","command":"setBreakpoints","arguments":{"source":{"path":"$DIR/main.kup"},"breakpoints":[{"line":4}]}}
    \\< "id":2,"verified":false
    \\> {"seq":5,"type":"request","command":"setExceptionBreakpoints","arguments":{"filters":["uncaught"]}}
    \\< "request_seq":5,"success":true
    \\> {"seq":6,"type":"request","command":"configurationDone"}
    \\< "reason":"breakpoint"
    \\> {"seq":7,"type":"request","command":"threads"}
    \\< "threads":[{"id":1
    \\> {"seq":8,"type":"request","command":"stackTrace","arguments":{"threadId":1}}
    \\< "name":"twice"
    \\> {"seq":9,"type":"request","command":"scopes","arguments":{"frameId":3}}
    \\< "name":"Locals"
    \\> {"seq":10,"type":"request","command":"variables","arguments":{"variablesReference":1}}
    \\< "name":"n","value":"1"
    \\> {"seq":11,"type":"request","command":"next","arguments":{"threadId":1}}
    \\< "reason":"step"
    \\> {"seq":12,"type":"request","command":"evaluate","arguments":{"expression":"r + 100","frameId":3,"context":"repl"}}
    \\< "result":"102"
    \\> {"seq":13,"type":"request","command":"stepOut","arguments":{"threadId":1}}
    \\< "event":"stopped"
    \\> {"seq":14,"type":"request","command":"setBreakpoints","arguments":{"source":{"path":"$DIR/lib.kup"},"breakpoints":[]}}
    \\< "breakpoints":[]
    \\> {"seq":15,"type":"request","command":"continue","arguments":{"threadId":1}}
    \\< "hitBreakpointIds":[2]
    \\> {"seq":16,"type":"request","command":"stepIn","arguments":{"threadId":1,"granularity":"statement"}}
    \\< "output":"[22, 24]\n"
    \\> {"seq":17,"type":"request","command":"continue","arguments":{"threadId":1}}
    \\< "exitCode":0
    \\< "event":"terminated"
    \\> {"seq":18,"type":"request","command":"disconnect"}
    \\< "request_seq":18,"success":true
;

/// A run that would never end, paused, looked at, and ended by the client.
pub const TERMINATED =
    \\> {"seq":1,"type":"request","command":"initialize","arguments":{"supportsInvalidatedEvent":true}}
    \\< "request_seq":1,"success":true
    \\> {"seq":2,"type":"request","command":"launch","arguments":{"program":"$DIR/endless.kup"}}
    \\< "event":"initialized"
    \\> {"seq":3,"type":"request","command":"configurationDone"}
    \\< "request_seq":3,"success":true
    \\> {"seq":4,"type":"request","command":"pause","arguments":{"threadId":1}}
    \\< "reason":"pause"
    \\> {"seq":5,"type":"request","command":"evaluate","arguments":{"expression":"i = [1, 2]","context":"repl"}}
    \\< "indexedVariables":2
    \\> {"seq":6,"type":"request","command":"variables","arguments":{"variablesReference":1,"start":1,"count":1}}
    \\< "name":"[1]","value":"2"
    \\> {"seq":7,"type":"request","command":"evaluate","arguments":{"expression":"i","context":"hover"}}
    \\< "request_seq":7,"success":true
    \\> {"seq":8,"type":"request","command":"breakpointLocations","arguments":{"source":{"path":"$DIR/endless.kup"},"line":1,"endLine":4}}
    \\< "breakpoints":[{"line":1
    \\> {"seq":9,"type":"request","command":"loadedSources"}
    \\< "name":"endless.kup"
    \\> {"seq":10,"type":"request","command":"cancel","arguments":{"requestId":5}}
    \\< "request_seq":10,"success":true
    \\> {"seq":11,"type":"request","command":"terminate"}
    \\< "exitCode":1
    \\< "event":"terminated"
    \\> {"seq":12,"type":"request","command":"disconnect"}
    \\< "request_seq":12,"success":true
;

/// The client leaves while the script runs.
pub const DISCONNECTED =
    \\> {"seq":1,"type":"request","command":"initialize"}
    \\< "request_seq":1,"success":true
    \\> {"seq":2,"type":"request","command":"launch","arguments":{"program":"$DIR/endless.kup","noDebug":true}}
    \\< "event":"initialized"
    \\> {"seq":3,"type":"request","command":"configurationDone"}
    \\< "request_seq":3,"success":true
    \\> {"seq":4,"type":"request","command":"disconnect","arguments":{"terminateDebuggee":true}}
    \\< "request_seq":4,"success":true
;

pub const ALL = [_][]const u8{ WHOLE, TERMINATED, DISCONNECTED };
