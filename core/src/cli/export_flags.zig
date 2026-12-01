//! The export options `kupcad build` takes (`-o`, repeatable, `--format`, `--draco`,
//! `--draco-bits`, `--stroke-width`, `--mtl`, `--bom`, `--split`) and the files they ask
//! for once the script has run: `ExportFlags.take` reads one, `settle` checks they fit
//! together and picks each output's format, `prepare` sets the VM to the engine a format
//! needs the script built on, and `write` writes the model to each output (or a file per
//! part, PartFileNames naming them) and the parts list. Under `--watch`, each build writes them.

const std = @import("std");
const owned_keys = @import("../core/owned_keys.zig");
const api = @import("../api.zig");
const parts_mod = @import("../exporters/parts.zig");
const naming = @import("../exporters/names.zig");
const geom = @import("../core/geometry_handle.zig");
const VM = @import("../vm/vm.zig").VM;
const Reporter = @import("reporter.zig").Reporter;
const progress = @import("progress.zig");
const Taken = @import("param_flags.zig").Taken;

/// Formats an export can write; the tag names are what `--format` accepts.
const Format = api.ExportFormat;

/// Used only when no `-o` is given and no `--format` either.
const DEFAULT_FORMAT: Format = .glb;
/// The format `--split` writes its parts in, without `--format`: what a slicer reads.
const DEFAULT_SPLIT_FORMAT: Format = .stl;
/// The material library the parts of a `--split` share.
const SPLIT_MTL_NAME = "materials.mtl";
const MAX_DRACO_BITS = @import("../exporters/3d/gltf.zig").MAX_DRACO_POSITION_BITS;
/// The most bytes of a part's name its `--split` file keeps: a file system takes 255 bytes
/// for a name, which leaves room for a number (`_12`) and the extension. A longer name failed
/// to write after the parts before it were written.
const MAX_PART_NAME_BYTES = 200;
/// The names Windows gives its devices, in any case and with any extension (`con.stl` is the
/// console): a part named so gets a `_` after its name.
const WINDOWS_DEVICE_NAMES = [_][]const u8{ "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9" };

/// The options' lines of a command's USAGE.
pub const USAGE =
    \\  -o, --output <file>       Output path; its extension picks the format
    \\                            (
++ Format.EXTENSIONS ++ "); repeatable, the one run written to each\n" ++
    "  -f, --format <name>       " ++ Format.NAMES ++ " (glb when there is no -o)\n" ++
    \\  -d, --draco               Compress glb and gltf meshes with Draco
    \\      --draco-bits <n>      Quantize Draco's positions to n bits, 1 to 30 (14: an
    \\                            error of a part's size / 16384); finer files are larger
    \\      --stroke-width <mm>   An svg's outline width (0.1), e.g. a laser's hairline
    \\      --mtl                 Also write the materials of an obj as a library beside it
    \\                            (<output>.mtl; materials.mtl with --split)
    \\      --bom <file.json>     Also write the model's parts list: each part, how many
    \\                            copies, its volume, size and mass
    \\      --split <dir>         Write each part to its own file in <dir>, as made
    \\                            (not placed), named after it (stl unless -f says)
    \\
;

/// A file the model is written to, and as what.
pub const Output = struct {
    /// `-o`'s, or null for the input's name with the format's extension, beside it.
    path: ?[]const u8,
    format: Format,
};

/// What an export was asked for.
pub const ExportFlags = struct {
    /// Each `-o`, in order; without one the model goes next to the input, named after it.
    output_paths: std.ArrayList([]const u8) = .empty,
    /// The files the model is written to, one per `-o`, once `settle` has made them.
    outputs: std.ArrayList(Output) = .empty,
    /// What `--split` writes its parts as, once `settle` has picked it.
    split_format: Format = DEFAULT_SPLIT_FORMAT,
    /// `--format`, when given.
    explicit_format: ?Format = null,
    use_draco: bool = false,
    /// `--draco-bits`, when given.
    draco_bits: ?u8 = null,
    /// `--stroke-width`, when given.
    stroke_width: ?f64 = null,
    /// `--mtl`: an OBJ names its materials, written to a library beside it.
    use_mtl: bool = false,
    /// `--bom`: where the parts list goes, besides the model.
    bom_path: ?[]const u8 = null,
    /// `--split`: the directory a file per part goes in, instead of one model file.
    split_dir: ?[]const u8 = null,

    pub fn deinit(self: *ExportFlags, allocator: std.mem.Allocator) void {
        self.output_paths.deinit(allocator);
        self.outputs.deinit(allocator);
    }

    /// Takes `arg`, and the value after it from `args` (`next() ?[]const u8`), when it is
    /// one of the export options.
    pub fn take(self: *ExportFlags, allocator: std.mem.Allocator, arg: []const u8, args: anytype, reporter: Reporter) !Taken {
        if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--output")) {
            try self.output_paths.append(allocator, flagValue(args, arg, "output path", reporter) orelse return .refused);
        } else if (std.mem.eql(u8, arg, "-d") or std.mem.eql(u8, arg, "--draco")) {
            self.use_draco = true;
        } else if (std.mem.eql(u8, arg, "--draco-bits")) {
            const text = flagValue(args, arg, "bit count", reporter) orelse return .refused;
            self.draco_bits = std.fmt.parseInt(u8, text, 10) catch null;
            if (self.draco_bits == null or self.draco_bits.? == 0 or self.draco_bits.? > MAX_DRACO_BITS) {
                reporter.err("Error: --draco-bits must be a whole number from 1 to {d}, got '{s}'\n", .{ MAX_DRACO_BITS, text });
                return .refused;
            }
        } else if (std.mem.eql(u8, arg, "--stroke-width")) {
            const text = flagValue(args, arg, "width", reporter) orelse return .refused;
            const width = std.fmt.parseFloat(f64, text) catch std.math.nan(f64);
            if (!(width > 0) or !std.math.isFinite(width)) {
                reporter.err("Error: --stroke-width must be a positive number of millimetres, got '{s}'\n", .{text});
                return .refused;
            }
            self.stroke_width = width;
        } else if (std.mem.eql(u8, arg, "--mtl")) {
            self.use_mtl = true;
        } else if (std.mem.eql(u8, arg, "--split")) {
            self.split_dir = flagValue(args, arg, "directory", reporter) orelse return .refused;
        } else if (std.mem.eql(u8, arg, "--bom")) {
            self.bom_path = flagValue(args, arg, "parts list path", reporter) orelse return .refused;
        } else if (std.mem.eql(u8, arg, "-f") or std.mem.eql(u8, arg, "--format")) {
            const name = flagValue(args, arg, "format", reporter) orelse return .refused;
            self.explicit_format = Format.parse(name) orelse {
                reporter.err("Error: Unsupported format '{s}'. Allowed: {s}\n", .{ name, Format.NAMES });
                return .refused;
            };
        } else return .other;
        return .taken;
    }

    /// Picks the format of each output (or of `--split`'s files) from `--format` and the
    /// `-o` extensions; false, the refusal reported, when they don't make one or the other
    /// options fit none of them.
    pub fn settle(self: *ExportFlags, allocator: std.mem.Allocator, reporter: Reporter) !bool {
        if (self.split_dir != null) {
            if (self.output_paths.items.len > 0) {
                reporter.err("Error: --split writes a file per part into its directory; leave out -o\n", .{});
                return false;
            }
            self.split_format = self.explicit_format orelse DEFAULT_SPLIT_FORMAT;
            return self.fitsFormats(&.{self.split_format}, reporter);
        }
        const paths = self.output_paths.items;
        if (paths.len > 1 and self.explicit_format != null) {
            reporter.err("Error: --format picks the format of one -o; with several, each one's extension picks its own\n", .{});
            return false;
        }
        if (paths.len == 0) {
            try self.outputs.append(allocator, .{ .path = null, .format = self.explicit_format orelse DEFAULT_FORMAT });
        }
        for (paths) |path| {
            const format = resolveFormat(self.explicit_format, path, reporter) orelse return false;
            try self.outputs.append(allocator, .{ .path = path, .format = format });
        }
        // One run feeds every output, on one engine: STEP's exact one can't make the others yet
        const outputs = self.outputs.items;
        for (outputs[1..]) |output| {
            if (output.format.requiredEngine() != outputs[0].format.requiredEngine()) {
                const exact = if (outputs[0].format.requiredEngine() != null) outputs[0] else output;
                reporter.err("Error: '{s}' is built on the exact B-Rep engine, which can't write the other outputs yet: build it on its own\n", .{exact.path.?});
                return false;
            }
        }
        var formats: [@typeInfo(Format).@"enum".field_names.len]Format = undefined;
        var count: usize = 0;
        for (outputs) |output| {
            if (std.mem.findScalar(Format, formats[0..count], output.format) != null) continue;
            formats[count] = output.format;
            count += 1;
        }
        return self.fitsFormats(formats[0..count], reporter);
    }

    /// Whether the format options each fit one of `formats` at least (and apply to those
    /// they fit); false, the refusal reported, for one that fits none. Draco is a glTF
    /// mesh-compression extension: the other exporters would drop it without a word.
    fn fitsFormats(self: *const ExportFlags, formats: []const Format, reporter: Reporter) bool {
        if (self.use_draco and !anyFormat(formats, Format.supportsDraco)) {
            reporter.err("Error: --draco only applies to glb and gltf output, not {f}\n", .{FormatList{ .formats = formats }});
            return false;
        }
        if (self.draco_bits != null and !self.use_draco) {
            reporter.err("Error: --draco-bits sets Draco's precision; add --draco to compress\n", .{});
            return false;
        }
        if (self.stroke_width != null and !anyFormat(formats, Format.supportsStrokeWidth)) {
            reporter.err("Error: --stroke-width only applies to svg output, not {f}\n", .{FormatList{ .formats = formats }});
            return false;
        }
        if (self.use_mtl and !anyFormat(formats, Format.supportsMaterialLibrary)) {
            reporter.err("Error: --mtl only applies to obj output, not {f}\n", .{FormatList{ .formats = formats }});
            return false;
        }
        return true;
    }

    /// The engine the script must be built on for the outputs (STEP's exact B-Rep), if any;
    /// after `settle`, the outputs agree on it.
    pub fn requiredEngine(self: *const ExportFlags) ?geom.EngineType {
        if (self.split_dir != null) return self.split_format.requiredEngine();
        return self.outputs.items[0].format.requiredEngine();
    }

    /// Sets `vm` to build on the engine the outputs need, if they need one.
    pub fn prepare(self: *const ExportFlags, vm: *VM) !void {
        try vm.setRunEngine(self.requiredEngine() orelse return);
    }

    /// Writes what was asked for, the model of `vm` (run from `input_path`) or a file per
    /// part, then the parts list; false, the failure reported, when one can't be written.
    pub fn write(self: *const ExportFlags, allocator: std.mem.Allocator, vm: *VM, input_path: []const u8, reporter: Reporter) !bool {
        if (self.split_dir) |dir| {
            if (!try self.writeSplit(allocator, vm, dir, reporter)) return false;
        } else for (self.outputs.items) |output| {
            if (!try self.writeModel(allocator, vm, output, input_path, reporter)) return false;
        }
        if (self.bom_path) |path| return writeBom(allocator, vm, path, reporter);
        return true;
    }

    /// How a file in `format` is written, the options that fit it applied, an OBJ naming
    /// `mtl_name` as its library.
    fn exportOptions(self: *const ExportFlags, format: Format, mtl_name: ?[]const u8) api.ExportOptions {
        var out: api.ExportOptions = .{ .draco = self.use_draco and format.supportsDraco(), .mtl_name = mtl_name };
        if (self.draco_bits) |bits| out.draco_bits = bits;
        if (self.stroke_width) |width| out.stroke_width = width;
        return out;
    }

    /// Writes the model to `output`, or next to the input named after it; false, the
    /// failure reported, when it can't be exported. A failure the script can read about was
    /// raised (and reported) by the VM.
    fn writeModel(self: *const ExportFlags, allocator: std.mem.Allocator, vm: *VM, output: Output, input_path: []const u8, reporter: Reporter) !bool {
        const extension = output.format.extension();
        const generated = if (output.path == null) blk: {
            const stem = std.fs.path.stem(input_path);
            const dir = std.fs.path.dirname(input_path) orelse break :blk try allocator.print("{s}{s}", .{ stem, extension });
            break :blk try allocator.print("{s}{c}{s}{s}", .{ dir, std.fs.path.sep, stem, extension });
        } else null;
        defer if (generated) |path| allocator.free(path);
        const path = output.path orelse generated.?;
        const mtl_path = if (self.use_mtl and output.format.supportsMaterialLibrary()) try api.materialLibraryPath(allocator, path) else null;
        defer if (mtl_path) |p| allocator.free(p);

        const exporting = self.exportOptions(output.format, if (mtl_path) |p| std.fs.path.basename(p) else null);
        progress.stage("writing {s}", .{std.fs.path.basename(path)});
        const bytes = api.exportModelFromVm(allocator, vm, output.format, exporting) catch |err| {
            try reportExportFailure(allocator, vm, reporter, err, path);
            return false;
        };
        defer allocator.free(bytes);
        if (!writeOutput(reporter, path, bytes)) return false;
        reporter.out("Successfully built {s} ({d} bytes)\n", .{ path, bytes.len });
        if (mtl_path) |p| return writeMaterialLibrary(allocator, vm, p, reporter);
        return true;
    }

    /// Writes each part of the model to its own file in `dir` (`--split`), named by
    /// PartFileNames, and with `--mtl` the one library they share; false, the failure
    /// reported, when the model can't be written.
    fn writeSplit(self: *const ExportFlags, allocator: std.mem.Allocator, vm: *VM, dir: []const u8, reporter: Reporter) !bool {
        const exporting = self.exportOptions(self.split_format, if (self.use_mtl) SPLIT_MTL_NAME else null);
        progress.stage("writing the parts to {s}", .{dir});
        const files = api.exportPartsFromVm(allocator, vm, self.split_format, exporting) catch |err| {
            try reportExportFailure(allocator, vm, reporter, err, dir);
            return false;
        };
        defer {
            api.freePartFiles(allocator, files);
            allocator.free(files);
        }
        const cwd = std.Io.Dir.cwd();
        cwd.createDirPath(reporter.io, dir) catch |err| return reportWriteFailure(reporter, dir, err);
        if (self.use_mtl) {
            const path = try std.fs.path.join(allocator, &.{ dir, SPLIT_MTL_NAME });
            defer allocator.free(path);
            if (!try writeMaterialLibrary(allocator, vm, path, reporter)) return false;
        }
        // Every file's path first: a name that can't be written used to stop the split after
        // the files before it were
        var paths: std.ArrayList([]u8) = .empty;
        defer {
            for (paths.items) |path| allocator.free(path);
            paths.deinit(allocator);
        }
        var names: PartFileNames = .{};
        defer names.deinit(allocator);
        // Unnamed files are numbered per kind: part_1, part_2 and path_1 (parts_mod.fallbackName)
        var unnamed = std.EnumArray(parts_mod.ShapeKind, usize).initFill(0);
        for (files) |file| {
            const number = unnamed.getPtr(file.kind);
            if (file.name == null) number.* += 1;
            const name = try names.next(allocator, file.name, file.kind, number.*, self.split_format.extension()[1..]);
            defer allocator.free(name);
            const path = try std.fs.path.join(allocator, &.{ dir, name });
            errdefer allocator.free(path);
            try paths.append(allocator, path);
        }
        for (files, paths.items) |file, path| {
            cwd.writeFile(reporter.io, .{ .sub_path = path, .data = file.bytes }) catch |err| return reportWriteFailure(reporter, path, err);
            reporter.out("Wrote {s} ({d} {s})\n", .{ path, file.count, if (file.count == 1) "copy" else "copies" });
        }
        return true;
    }
};

fn anyFormat(formats: []const Format, comptime fits: fn (Format) bool) bool {
    for (formats) |format| if (fits(format)) return true;
    return false;
}

/// "stl", "stl or obj": formats as an error names them.
const FormatList = struct {
    formats: []const Format,

    pub fn format(self: FormatList, w: *std.Io.Writer) std.Io.Writer.Error!void {
        for (self.formats, 0..) |f, i| {
            if (i > 0) try w.writeAll(" or ");
            try w.writeAll(@tagName(f));
        }
    }
};

/// Picks the export format. A recognized `-o` extension decides it, and an explicit
/// `--format` must agree with it; an unrecognized extension needs `--format`. Without
/// `-o` the output name is derived from the format, so the default cannot mislabel it.
/// Reports and returns null when the combination is ambiguous or contradictory.
fn resolveFormat(explicit: ?Format, output_path: ?[]const u8, reporter: Reporter) ?Format {
    const path = output_path orelse return explicit orelse DEFAULT_FORMAT;
    const ext = std.fs.path.extension(path);
    if (Format.forExtension(ext)) |inferred| {
        if (explicit) |chosen| {
            if (chosen != inferred) {
                reporter.err("Error: --format {s} conflicts with output extension {s}\n", .{ @tagName(chosen), ext });
                return null;
            }
        }
        return inferred;
    }
    if (explicit) |chosen| return chosen;
    reporter.err("Error: Cannot infer the format from output path '{s}'. Use an extension ({s}) or pass --format.\n", .{ path, Format.EXTENSIONS });
    return null;
}

/// The value after flag `arg`, or null, reported as a missing `what`.
fn flagValue(args: anytype, arg: []const u8, comptime what: []const u8, reporter: Reporter) ?[]const u8 {
    return args.next() orelse {
        reporter.err("Error: Missing " ++ what ++ " after {s}\n", .{arg});
        return null;
    };
}

/// Why the model wasn't written to `path`: empty (the export's error.NoGeometry), past the
/// run's time limit (error.Canceled, said as the VM said it), or the error (a script error the
/// VM has already reported is error.RuntimeError).
fn reportExportFailure(allocator: std.mem.Allocator, vm: *const VM, reporter: Reporter, err: anyerror, path: []const u8) !void {
    if (err == error.NoGeometry) {
        reporter.err("Error: the model is empty, there is nothing to write to '{s}'\n", .{path});
        const said = try std.fmt.allocPrint(allocator, "the model is empty, there is nothing to write to '{s}'", .{path});
        defer allocator.free(said);
        reporter.fail(.{ .kind = "export", .message = said, .file = path });
        return;
    }
    reporter.err("Export failed: {}\n", .{err});
    // Past the run's time limit: the VM said so, as it says a runtime error (VM.failTimeLimit)
    const message = if (err == error.Canceled) vm.last_error orelse @errorName(err) else @errorName(err);
    reporter.fail(.{ .kind = "export", .message = message, .file = path });
}

/// Writes the model's material library (`--mtl`) to `path`; false, the failure reported, when
/// it can't be written.
fn writeMaterialLibrary(allocator: std.mem.Allocator, vm: *VM, path: []const u8, reporter: Reporter) !bool {
    const bytes = try api.exportMaterialLibrary(allocator, vm);
    defer allocator.free(bytes);
    if (!writeOutput(reporter, path, bytes)) return false;
    reporter.out("Wrote {s} ({d} bytes)\n", .{ path, bytes.len });
    return true;
}

/// Writes `bytes` to `path`, making the folders it's in first (as `--split` makes its
/// own); false, the failure reported, when it can't be written.
fn writeOutput(reporter: Reporter, path: []const u8, bytes: []const u8) bool {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |dir| cwd.createDirPath(reporter.io, dir) catch |err| return reportWriteFailure(reporter, path, err);
    cwd.writeFile(reporter.io, .{ .sub_path = path, .data = bytes }) catch |err| return reportWriteFailure(reporter, path, err);
    return true;
}

/// Why `path` wasn't written: the file, and the error (a folder that isn't there, say). The
/// error alone reached the top, `Error: FileNotFound`, naming nothing.
fn reportWriteFailure(reporter: Reporter, path: []const u8, err: anyerror) bool {
    reporter.err("Error: Could not write '{s}': {s}\n", .{ path, @errorName(err) });
    reporter.fail(.{ .kind = "write", .message = @errorName(err), .file = path });
    return false;
}

/// Writes the model's parts list to `path` (`--bom`); false, the failure reported, when it
/// can't be made. A part the script can read about (a B-Rep one has no volume yet) was
/// raised by the VM.
fn writeBom(allocator: std.mem.Allocator, vm: *VM, path: []const u8, reporter: Reporter) !bool {
    progress.stage("writing the parts list", .{});
    const parts = api.billOfMaterials(allocator, vm) catch |err| {
        reporter.err("Parts list failed: {}\n", .{err});
        reporter.fail(.{ .kind = "export", .message = @errorName(err), .file = path });
        return false;
    };
    defer allocator.free(parts);
    if (!writeOutput(reporter, path, parts)) return false;
    reporter.out("Wrote the parts list to {s}\n", .{path});
    return true;
}

/// The file names `--split` gives the parts: a part's name with what a file name can't hold
/// replaced by `_`, cut to MAX_PART_NAME_BYTES and kept off Windows' device names, "part N"
/// (its number in the list) for one without a name, and a number after one already given
/// ("bolt 2"), case aside, as macOS and Windows compare names.
pub const PartFileNames = struct {
    /// The names given, lowercased, owned.
    taken: std.StringHashMapUnmanaged(void) = .empty,

    pub fn deinit(self: *PartFileNames, allocator: std.mem.Allocator) void {
        owned_keys.deinit(&self.taken, allocator, .borrowed);
    }

    /// The next part's file name, with `extension`; caller owns it.
    pub fn next(self: *PartFileNames, allocator: std.mem.Allocator, part_name: ?[]const u8, kind: parts_mod.ShapeKind, number: usize, extension: []const u8) ![]u8 {
        const safe = try safeName(allocator, part_name orelse "");
        defer allocator.free(safe);
        const base = if (safe.len > 0) try allocator.dupe(u8, safe) else try parts_mod.fallbackName(allocator, kind, number);
        defer allocator.free(base);
        var copy: usize = 1;
        while (true) : (copy += 1) {
            const stem = try naming.numberedName(allocator, base, copy);
            defer allocator.free(stem);
            const key = try std.ascii.allocLowerString(allocator, stem);
            const entry = self.taken.getOrPut(allocator, key) catch |err| {
                allocator.free(key);
                return err;
            };
            if (entry.found_existing) {
                allocator.free(key);
                continue;
            }
            return allocator.print("{s}.{s}", .{ stem, extension });
        }
    }

    /// `name` without what a file name can't hold (separators, the characters Windows
    /// reserves, control characters), cut to MAX_PART_NAME_BYTES (whole UTF-8 characters),
    /// without spaces or dots at either end, and with a `_` after a Windows device's name.
    fn safeName(allocator: std.mem.Allocator, name: []const u8) ![]u8 {
        const kept = try allocator.dupe(u8, name);
        defer allocator.free(kept);
        for (kept) |*c| switch (c.*) {
            '/', '\\', ':', '*', '?', '"', '<', '>', '|', 0...0x1f, 0x7f => c.* = '_',
            else => {},
        };
        var end = @min(kept.len, MAX_PART_NAME_BYTES);
        // Not inside a character: a continuation byte is 0b10xxxxxx
        while (end < kept.len and end > 0 and kept[end] & 0xc0 == 0x80) end -= 1;
        const safe = std.mem.trim(u8, kept[0..end], " .");
        const device = safe[0 .. std.mem.findScalar(u8, safe, '.') orelse safe.len];
        for (WINDOWS_DEVICE_NAMES) |reserved| {
            if (std.ascii.eqlIgnoreCase(device, reserved)) return std.mem.concat(allocator, u8, &.{ device, "_", safe[device.len..] });
        }
        return allocator.dupe(u8, safe);
    }
};
