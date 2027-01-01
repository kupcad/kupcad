//! The script a debug adapter's client launched, set up as `kupcad run` sets one up, its output
//! the client's.

const std = @import("std");
const VM = @import("../vm/vm.zig").VM;
const ScriptSession = @import("../session/session.zig").ScriptSession;
const NativeVfs = @import("../vfs/native.zig").NativeVfs;
const build_cmd = @import("build_cmd.zig");
const time_flag = @import("time_flag.zig");
const Adapter = @import("dap_adapter.zig").Adapter;
const Output = @import("dap_output.zig").Output;
const Reporter = @import("reporter.zig").Reporter;
const ScriptOptions = @import("script_options.zig").ScriptOptions;
const ScriptRoot = @import("script_root.zig").ScriptRoot;

/// The script launched: what `kupcad run` makes of it. Stays where it is, as the VM points
/// into its session.
pub const Launched = struct {
    adapter: *Adapter,
    options: ScriptOptions,
    root: ScriptRoot,
    disk: NativeVfs,
    session: ScriptSession,
    source: []u8,

    /// Makes it, in a place of its own, of the script `program` with the values `params`; null, why
    /// told to `reporter`, where that can't be.
    pub fn create(adapter: *Adapter, program: []const u8, params: std.json.ObjectMap, reporter: Reporter) !?*Launched {
        const self = try adapter.allocator.create(Launched);
        errdefer adapter.allocator.destroy(self);
        if (try self.open(adapter, program, params, reporter)) return self;
        adapter.allocator.destroy(self);
        return null;
    }

    fn open(self: *Launched, adapter: *Adapter, program: []const u8, params: std.json.ObjectMap, reporter: Reporter) !bool {
        const allocator = adapter.allocator;
        if (!std.fs.path.isAbsolute(program)) {
            reporter.err("'{s}' is no absolute path", .{program});
            return false;
        }
        const input = try allocator.dupe(u8, program);
        self.* = .{
            .adapter = adapter,
            .options = .{ .input_path = input, .memory_limit = adapter.options.memory_limit },
            .root = undefined,
            .disk = undefined,
            .session = undefined,
            .source = undefined,
        };
        var opened = false;
        defer if (!opened) self.freeOptions(allocator);
        self.options.timeout_ms = time_flag.given(null, adapter.options.environ, reporter) catch return false;
        self.options.params = try adapter.options.params.clone(allocator);
        var why: ?[]u8 = null;
        defer if (why) |text| allocator.free(text);
        self.options.params.putObject(allocator, params, &why) catch |err| {
            if (err != error.InvalidParams) return err;
            reporter.err("{s}", .{why orelse "a value no parameter takes"});
            return false;
        };
        self.root = try ScriptRoot.open(adapter.io, allocator, input, reporter) orelse return false;
        defer if (!opened) self.root.deinit(adapter.io, allocator);
        self.disk = .init(adapter.io, self.root.dir);
        self.session = try .init(allocator, adapter.io, self.disk.vfs());
        defer if (!opened) self.session.deinit();
        self.source = try build_cmd.setUp(allocator, &self.session, &self.root, &self.options, null, null, reporter) orelse return false;
        const vm = &self.session.vm;
        vm.debugger_handler = null; // the terminal's, which this process has none of
        vm.mute_errors = true; // the client is told them, not the log
        vm.host.print_handler = printed;
        vm.host.note_handler = said;
        vm.host.warning_handler = warned;
        opened = true;
        return true;
    }

    fn freeOptions(self: *Launched, allocator: std.mem.Allocator) void {
        allocator.free(self.options.input_path);
        self.options.deinit(allocator);
    }

    pub fn destroy(self: *Launched) void {
        const allocator = self.adapter.allocator;
        allocator.free(self.source);
        self.session.deinit();
        self.root.deinit(self.adapter.io, allocator);
        self.freeOptions(allocator);
        allocator.destroy(self);
    }

    fn outputOf(vm: *VM) *Output {
        const session: *ScriptSession = @fieldParentPtr("vm", vm);
        const self: *Launched = @fieldParentPtr("session", session);
        return &self.adapter.output;
    }

    fn printed(vm: *VM, text: []const u8) void {
        outputOf(vm).write(.stdout, text);
    }

    fn said(vm: *VM, text: []const u8) void {
        outputOf(vm).write(.stderr, text);
    }

    fn warned(vm: *VM, message: []const u8) void {
        const output = outputOf(vm);
        for ([_][]const u8{ "warning: ", message, "\n" }) |part| output.write(.stderr, part);
    }
};
