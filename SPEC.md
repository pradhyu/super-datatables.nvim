# Architecture & Functional Specification — `super-datatables.nvim`

> **Status:** `v0.1.0` — Unified 2D Virtual Data Tables, Copy-on-Write CSV Editing & DuckDB Analytics for Neovim (`>= 0.10`).

## 1. Core Architectural Invariants

1. **One Unified 2D Grid UI (`ui/table_view.lua`)**:
   - All tabular formats (`CSV`, `TSV`, `DSV`, `JSON`, `JSONL/NDJSON`, `Parquet`, `.gz`, multi-file folders/globs) share a single virtualized grid renderer, highlight palette (`highlights.lua`), keyboard/mouse interaction model, AutoFilter, frequency histogram, `SUMMARIZE` profile, and multi-style text table exporter.
2. **Pluggable Backend Contract (`DuckDB` Primary + `Pure-Lua` Fallback)**:
   - Both `engine/views.lua` (`DuckBackend`) and `engine/lua_backend.lua` (`LuaBackend`) implement the identical async interface (`build_views`, `query_page`, `column_stats`, `value_frequencies`, `summarize`, `export`, `update_cell`, `save_edits`, `close`).
   - `engine = "auto"` uses DuckDB when installed and transparently falls back to `LuaBackend` for CSV/TSV/JSON/JSONL when `duckdb` is unavailable.
3. **Zero-Lag Raw Editor Highlighting (`ui/editor_hl.lua`)**:
   - Ephemeral `nvim_set_decoration_provider` decorates only visible viewport lines in raw CSV/TSV/DSV and JSON/JSONC/JSONL/NDJSON edit buffers with 10-color Rainbow Columns (or nesting depth for pretty JSON) and full-width Alternating Row Backgrounds.
4. **Clean Separation from Document-Level JSON Tools**:
   - Non-table JSON workbench features (AST Tree Explorer, `jq` Playground, JSONPath breadcrumb, JSON Schema validator, Markdown→JSON) remain in `super-json.nvim`, which delegates `<leader>jT` / `<leader>jG` to `super-datatables.nvim` when installed.

## 2. Requirements & Traceability

- **REQ-01**: Unified multi-format loader (CSV/TSV/JSON/JSONL/Parquet/folders) with DuckDB-first + pure-Lua fallback (`lua/super_datatables/engine/sources.lua`)
- **REQ-02**: Colorscheme-adapted 10-color Rainbow Columns, Alternating Row Shading, Numeric Heatmaps, and 4 Border Themes (`lua/super_datatables/highlights.lua`, `lua/super_datatables/ui/table_view.lua`)
- **REQ-03**: Copy-on-Write CSV/TSV cell editing with undo/redo and atomic comment-preserving save (`lua/super_datatables/engine/csv_parser.lua`, `lua/super_datatables/engine/views.lua`, `lua/super_datatables/engine/lua_backend.lua`)
- **REQ-04**: Ephemeral Rainbow & Zebra row highlighting in raw CSV/TSV/JSON/JSONL edit buffers (`lua/super_datatables/ui/editor_hl.lua`)
- **REQ-05**: Interactive Multi-Style Table Export (Markdown/ASCII/Unicode/Rounded/Grid/Simple) and DuckDB SQL Playground (`lua/super_datatables/engine/exporter.lua`, `lua/super_datatables/ui/modals.lua`, `lua/super_datatables/ui/sql_playground.lua`)
