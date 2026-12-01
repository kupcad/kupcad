//! The methods of the callable values, Proc (a lambda, a block taken with `&blk`) and Method
//! (`obj.method(:name)`), and their dispatch tables, `proc_methods` and `method_methods`:
//! `call` and `to_s`; `inspect` and the rest are Object's.

const value = @import("../../core/value.zig");
const VM = @import("../../vm/vm.zig").VM;
const Text = @import("../../vm/text.zig").Text;
const common = @import("common.zig");

/// The method a callable is called by.
pub const CALL = "call";

/// Whether `val` is called with `.call`: a Proc or a Method.
pub fn isCallable(val: value.Value) bool {
    return val.isClosure() or val.isBoundMethod();
}

/// Proc#call, Method#call: in the class's table so the class answers for it
/// (`f.respond_to?(:call)`). The VM runs the call itself, in the run loop it is written in
/// (vm.zig's executeInvoke), where its keywords, its block and a `break` are a call's own,
/// and `f.method(:call)` is `f` (Object#method): nothing reaches this.
fn callableCall(vm: *VM, receiver: value.Value, args: []const value.Value, block: ?*value.ObjClosure) !value.Value {
    _ = args;
    _ = block;
    return vm.fail(.RuntimeError, "{s}#" ++ CALL ++ " is the VM's to run", .{vm.typeName(receiver)});
}

/// Proc#to_s, Method#to_s: as `inspect` shows it (`#<Proc>`, `#<Method Array#size>`).
fn callableToS(vm: *VM, receiver: value.Value) !value.Value {
    var out: Text = .init(vm);
    defer out.deinit();
    try out.stringify(receiver, true);
    return out.toString();
}

/// Proc class method dispatch table
pub const proc_methods = [_]common.MethodDef{
    .{ .name = CALL, .func = common.wrapMethod(callableCall) },
    .{ .name = "to_s", .func = common.wrapMethod(callableToS) },
};

/// Method class method dispatch table
pub const method_methods = proc_methods;
