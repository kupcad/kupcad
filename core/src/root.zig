//! The root of the `kupcad` module (build.zig): what it exports to the CLI and other users,
//! and the `test` block that pulls in every test file.

pub const api = @import("api.zig");
pub const wasm = @import("wasm.zig");
pub const version = @import("version.zig");
pub const vm = @import("vm/vm.zig");
pub const chunk = @import("vm/chunk.zig");
pub const value = @import("core/value.zig");
pub const locus = @import("locus");
pub const manifest = @import("stdlib/manifest.zig");
/// For the WebAssembly tests (wasm_test.zig), which run scripts through this module.
pub const test_support = @import("test_support.zig");
/// How a host packs the files it gives a wasm build (the wasm tests pack them so).
pub const vfs_packed = @import("vfs/packed.zig");
pub const std_options = @import("log.zig").std_options;

pub const formatCode = api.formatCode;
pub const checkCode = api.checkCode;
pub const FormatterConfig = api.FormatterConfig;
pub const LinterConfig = api.LinterConfig;
pub const LinterDiagnostic = api.LinterDiagnostic;
pub const LineIndex = api.LineIndex;

test {
    _ = @import("api_test.zig");
    _ = @import("alloc_failure_test.zig");
    _ = @import("determinism_test.zig");
    _ = @import("importers_fuzz_test.zig");
    _ = @import("gen_grammar_test.zig");
    _ = @import("log_test.zig");

    // Compiler
    _ = @import("compiler/compiler_test.zig");
    _ = @import("compiler/wide_operands_test.zig");

    // Core
    _ = @import("core/ast_test.zig");
    _ = @import("core/bezier_test.zig");
    _ = @import("core/path_test.zig");
    _ = @import("core/subpath_test.zig");
    _ = @import("core/path_corners_test.zig");
    _ = @import("core/vec3_test.zig");
    _ = @import("core/identifier_test.zig");
    _ = @import("core/triangulate_test.zig");
    _ = @import("core/loft_test.zig");
    _ = @import("core/frames_test.zig");
    _ = @import("core/bspline_test.zig");
    _ = @import("tools/lint/finding_test.zig");
    _ = @import("preview/frame_test.zig");
    _ = @import("preview/build_test.zig");
    _ = @import("vm/run_report_test.zig");
    _ = @import("core/mesh_repair_test.zig");
    _ = @import("core/affine2_test.zig");
    _ = @import("core/affine3_test.zig");
    _ = @import("core/material_test.zig");
    _ = @import("exporters/names_test.zig");
    _ = @import("exporters/mesh_flaws_test.zig");
    _ = @import("vm/sequence_test.zig");
    _ = @import("session/exports_fingerprint_test.zig");
    _ = @import("core/rounded_rect_test.zig");
    _ = @import("frontend/document_test.zig");
    _ = @import("core/error_codes_test.zig");
    _ = @import("core/visitor_test.zig");
    _ = @import("registration_test.zig");
    _ = @import("layering_test.zig");
    _ = @import("tools/bench_test.zig");
    _ = @import("examples_test.zig");
    _ = @import("vm/dag_verifier_test.zig");
    _ = @import("pkg/providers/git_host_test.zig");
    _ = @import("pkg/clock_test.zig");
    _ = @import("core/owned_keys_test.zig");
    _ = @import("core/front_list_test.zig");
    _ = @import("core/process_memory_test.zig");
    _ = @import("pkg/string_map_test.zig");
    _ = @import("core/engine_config_test.zig");
    _ = @import("core/line_index_test.zig");
    _ = @import("core/limit_allocator_test.zig");
    _ = @import("core/limits_test.zig");
    _ = @import("core/resolver_test.zig");
    _ = @import("core/parent_map_test.zig");
    _ = @import("frontend/workspace_test.zig");
    _ = @import("core/value_test.zig");
    _ = @import("core/param_values_test.zig");
    _ = @import("core/param_rules_test.zig");
    _ = @import("stdlib/params_test.zig");
    _ = @import("stdlib/collections_test.zig");
    _ = @import("stdlib/format_test.zig");
    _ = @import("stdlib/random_test.zig");
    _ = @import("stdlib/vector_test.zig");
    _ = @import("stdlib/data_test.zig");
    _ = @import("stdlib/comparable_test.zig");
    _ = @import("stdlib/transform_test.zig");
    _ = @import("stdlib/json_test.zig");
    _ = @import("stdlib/json_fuzz_test.zig");
    _ = @import("stdlib/bom_test.zig");
    _ = @import("stdlib/font_test.zig");
    _ = @import("core/json_input_test.zig");
    _ = @import("core/import_kind_test.zig");
    _ = @import("core/placement_test.zig");
    _ = @import("core/text_test.zig");
    _ = @import("pkg/semver_test.zig");
    _ = @import("core/import_path_test.zig");

    // Daemon
    _ = @import("session/repl_test.zig");
    _ = @import("session/session_test.zig");
    _ = @import("session/watcher_test.zig");
    _ = @import("cli/viewport_ws_test.zig");

    // exports
    _ = @import("exporters/3d/gltf_test.zig");
    _ = @import("exporters/3d/stl_test.zig");
    _ = @import("exporters/3d/obj_test.zig");
    _ = @import("exporters/zip_test.zig");
    _ = @import("exporters/xml_test.zig");
    _ = @import("core/json_text_test.zig");
    _ = @import("exporters/3d/threemf_test.zig");
    _ = @import("exporters/2d/svg_test.zig");
    _ = @import("exporters/2d/dxf_test.zig");
    _ = @import("exporters/2d/dxf_read_test.zig");
    _ = @import("exporters/2d/css_test.zig");
    _ = @import("exporters/2d/svg_read_test.zig");
    _ = @import("exporters/2d/curves_test.zig");
    _ = @import("exporters/2d/sketch_curves_test.zig");
    _ = @import("stdlib/paths_test.zig");
    _ = @import("stdlib/drawing_import_test.zig");
    _ = @import("stdlib/mesh_import_test.zig");
    _ = @import("exporters/3d/obj_read_test.zig");
    _ = @import("exporters/3d/threemf_read_test.zig");

    // Frontends
    _ = @import("frontend/lexer_test.zig");
    _ = @import("frontend/parser_test.zig");
    _ = @import("frontend/fuzz_test.zig");

    // Kernels
    _ = @import("kernel/engines/manifold/driver_test.zig");
    _ = @import("kernel/engines/brep/driver_test.zig");
    _ = @import("kernel/interrupt_test.zig");

    // CLI & Config Tests
    _ = @import("cli/build_cmd_test.zig");
    _ = @import("cli/reporter_test.zig");
    _ = @import("cli/memory_flag_test.zig");
    _ = @import("cli/time_flag_test.zig");
    _ = @import("cli/watch_test.zig");
    _ = @import("cli/debugger_test.zig");
    _ = @import("cli/dap_protocol_test.zig");
    _ = @import("cli/dap_output_test.zig");
    _ = @import("cli/dap_paths_test.zig");
    _ = @import("cli/dap_adapter_test.zig");
    _ = @import("cli/dap_fuzz_test.zig");
    _ = @import("cli/repl_fuzz_test.zig");
    _ = @import("cli/line_editor_test.zig");
    _ = @import("cli/terminal_mode_test.zig");
    _ = @import("cli/repl_cmd_test.zig");
    _ = @import("cli/run_cmd_test.zig");
    _ = @import("cli/test_cmd_test.zig");
    _ = @import("cli/lsp_definition_test.zig");
    _ = @import("cli/config_test.zig");
    _ = @import("cli/diagnostic_report_test.zig");
    _ = @import("cli/options_test.zig");
    _ = @import("cli/lsp_actions_test.zig");
    _ = @import("cli/lsp_hints_test.zig");
    _ = @import("cli/fmt_test.zig");
    _ = @import("cli/walker_test.zig");
    _ = @import("cli/progress_test.zig");

    // Kernels
    _ = @import("kernel/kernel_test.zig");
    _ = @import("kernel/mesh_check_test.zig");
    _ = @import("kernel/mesh_compare_test.zig");
    _ = @import("kernel/parity_test.zig");
    _ = @import("kernel/invariants_test.zig");

    // Package Manager & Registry
    _ = @import("pkg/manifest_test.zig");
    _ = @import("pkg/lockfile_test.zig");
    _ = @import("pkg/paths_test.zig");
    _ = @import("pkg/cafs_test.zig");
    _ = @import("pkg/resolver_test.zig");
    _ = @import("pkg/gc_test.zig");
    _ = @import("pkg/health_test.zig");
    _ = @import("pkg/store_test.zig");
    _ = @import("pkg/providers/fetcher_test.zig");
    _ = @import("pkg/validate_test.zig");
    _ = @import("pkg/http_client_test.zig");

    // Stdlib
    _ = @import("stdlib/stdlib_test.zig");

    // Docs
    _ = @import("tools/doc/docstring_test.zig");
    _ = @import("tools/doc/extractor_test.zig");
    _ = @import("tools/doc/doc_block_test.zig");

    // Dev tools
    _ = @import("tools/dev/ast_dumper_test.zig");
    _ = @import("tools/dev/disassembler_test.zig");
    _ = @import("tools/dev/brep_readiness_test.zig");
    _ = @import("tools/dev/brep_corpus_test.zig");
    _ = @import("tools/dev/case_rig_test.zig");
    _ = @import("tools/dev/brep_trace_test.zig");

    // Formatter Tests
    _ = @import("tools/fmt/formatter_test.zig");
    _ = @import("tools/fmt/equivalence_test.zig");
    _ = @import("tools/fmt/stability_test.zig");
    _ = @import("cli/pkg_cmd_test.zig");
    _ = @import("cli/doc_test.zig");
    _ = @import("cli/check_output_test.zig");
    _ = @import("core/string_escape_test.zig");
    _ = @import("core/substring_test.zig");
    _ = @import("core/hash_seed_test.zig");
    _ = @import("core/token_span_test.zig");
    _ = @import("tools/fmt/sort_imports_test.zig");

    // Linter Tests
    _ = @import("tools/lint/linter_test.zig");
    _ = @import("tools/lint/snapshot_test.zig");
    _ = @import("tools/lint/fixer_test.zig");
    _ = @import("tools/lint/rules/negative_dim_test.zig");
    _ = @import("tools/lint/rules/prefer_import_test.zig");
    _ = @import("tools/lint/rules/unused_vars_test.zig");
    _ = @import("tools/lint/rules/unreachable_code_test.zig");
    _ = @import("tools/lint/rules/self_subtraction_test.zig");
    _ = @import("tools/lint/rules/string_append_in_loop_test.zig");
    _ = @import("tools/lint/rules/array_append_in_loop_test.zig");
    _ = @import("tools/lint/rules/param_order_test.zig");
    _ = @import("tools/lint/rules/doc_comment_test.zig");
    _ = @import("tools/lint/shapes_run_test.zig");
    _ = @import("tools/lint/shapes_test.zig");
    _ = @import("tools/lint/rules/cad_rules_test.zig");

    // Debugger
    _ = @import("debug/debugging_test.zig");
    _ = @import("debug/debug_compile_test.zig");
    _ = @import("debug/paused_test.zig");
    _ = @import("debug/fuzz_test.zig");
    _ = @import("debug/stack_test.zig");
    _ = @import("debug/variables_test.zig");

    // VFS
    _ = @import("vfs/memory_test.zig");
    _ = @import("vfs/packed_test.zig");
    _ = @import("vfs/native_test.zig");
    _ = @import("vfs/readonly_test.zig");
    _ = @import("vfs/vfs_test.zig");

    // VM
    _ = @import("vm/chunk_test.zig");
    _ = @import("vm/dag_test.zig");
    _ = @import("vm/dag_evaluator_test.zig");
    _ = @import("vm/run_watch_test.zig");
    _ = @import("vm/kernel_stop_test.zig");
    _ = @import("vm/memory_test.zig");
    _ = @import("vm/import_test.zig");
    _ = @import("vm/attention_test.zig");
    _ = @import("vm/language_test.zig");
    _ = @import("vm/fuzz_test.zig");
    _ = @import("vm/host_test.zig");
    _ = @import("vm/profiler_test.zig");
    _ = @import("vm/validation_test.zig");
    _ = @import("vm/verifier_test.zig");
    _ = @import("vm/vm_test.zig");
    _ = @import("vm/instruction_hooks_test.zig");
    _ = @import("vm/vm_runtime_test.zig");
    _ = @import("vm/vm_exceptions_test.zig");
    _ = @import("vm/vm_cad_test.zig");
    _ = @import("vm/vm_classes_test.zig");
    _ = @import("vm/vm_blocks_test.zig");
    _ = @import("vm/vm_strings_test.zig");
    _ = @import("vm/vm_collections_test.zig");
    _ = @import("vm/vm_syntax_test.zig");
}
