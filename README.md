# super-datatables.nvim

Unified **2D Virtual Data Tables, Copy-on-Write CSV Editing & DuckDB Analytics** for Neovim (`>= 0.10`) — combining the best of `super-csv.nvim` and `super-json.nvim` into one cohesive, pure-Lua table powerhouse for **CSV, TSV, DSV, JSON, JSONL/NDJSON, Parquet, `.gz` archives, and multi-file folders/globs**.

---

## Features

* **Unified Multi-Format 2D Table View (`<leader>Dv` / `:SuperData open`)**:
  * **DuckDB-First + Pure-Lua Fallback**: Uses one persistent in-memory `duckdb :memory:` worker (`< 5ms` interactive queries, native CSV/TSV/JSON/JSONL/Parquet/`.gz`, recursive folders/globs with `union_by_name=true`, `filename=true`, `hive_partitioning=true`), and automatically falls back to a zero-dependency pure-Lua backend when `duckdb` is not installed.
  * **Rainbow Columns (`gr`) & Alternating Row Backgrounds (`gz`)**: 10-color theme-adapted rainbow palette (stable per column index during horizontal scroll) composing cleanly with alternating row shading, alternating column tints, `NULL` dimming, and numeric quantile heatmaps (`gm`).
  * **4 Viewport Border Themes (`gB` / `gA`)**: Switch live between `unicode`, `ascii`, `rounded`, and `heavy` borders.
  * **Excel-Style Ergonomics**: Frozen headers with type badges, pin/freeze columns (`gp`), hide/unhide (`gh`/`gH`), fuzzy column jump (`gc`), AutoFilter checklist + custom expressions (`f`), quick `==` (`fv`) / `!=` (`fx`), global search (`/`), type-aware sorting (`s`/`S`), and full mouse support.
  * **Copy-on-Write Cell Editing (`e`, `u`/`<C-r>`, `w`)**: Edit CSV/TSV cells inline with dirty cell indicators, undo/redo, and atomic disk saves preserving `#` comment lines.
  * **JSON Nesting & Analytics**: `STRUCT` dot-flattening (`d`/`D`), `UNNEST` array drill-down (`U`/`<CR>`, `<BS>` to pop back), root array switcher (`R`), Record Inspector Card (`K`), Value Frequency histogram (`gv`), `SUMMARIZE` statistical profile (`gs`), docked SQL bar (`gq`), floating Live SQL Playground (`gQ` / `<leader>Ds`), and `COPY TO` export (`X` → `.csv`, `.parquet`, `.json`, `.jsonl`).
  * **Multi-Style Text Table Generator (`gt`, `ym`, `ya`, `yu`)**: Interactive preview modal switching live between Markdown, ASCII, Unicode, Rounded, Grid, and Simple tables with code-fence toggle (`f`), yank (`y`), and save (`w`).
* **Raw Buffer Rainbow & Zebra Highlighting**:
  * Powered by Neovim's ephemeral `nvim_set_decoration_provider` (only decorates visible viewport lines — zero lag on huge files).
  * Works directly inside raw **CSV / TSV / DSV** (RFC 4180 quote-aware rainbow columns), **JSON / JSONC** (nesting-depth rainbow brackets & keys), and **JSONL / NDJSON** (per-field rainbow columns) buffers, toggled anywhere via `<leader>Dr` and `<leader>Dz`.

---

## Installation

### [lazy.nvim](https://github.com/folke/lazy.nvim)

```lua
{
  dir = vim.fn.expand("~/git/super-datatables.nvim"),
  name = "super-datatables.nvim",
  main = "super_datatables",
  ft = { "csv", "tsv", "json", "jsonc", "jsonl", "ndjson" },
  cmd = { "SuperData", "SuperDatatables", "SuperDatatablesReload" },
  opts = {
    engine = "auto",          -- "auto" (DuckDB -> pure-Lua fallback) | "duckdb" | "lua"
    rainbow_columns = true,   -- rainbow colors in BOTH Table View and Raw CSV/JSON Editor
    zebra_rows = true,        -- alternating row backgrounds in BOTH Table View and Raw Editor
    zebra_columns = true,     -- subtle alternating column tint in Table View
    heatmap = false,          -- numeric quantile heatmap (toggle live with `gm`)
    border_style = "unicode", -- "unicode" | "ascii" | "rounded" | "heavy"
    keymaps = {
      enabled = true,
      prefix = "<leader>D",
    },
  },
}
```

> **Integration with `super-json.nvim`**: When both plugins are installed, `super-json.nvim` keeps owning document-level JSON tools (Tree Explorer, `jq` Playground, JSONPath breadcrumb, Schema validation, Markdown→JSON) and automatically delegates `<leader>jT` / `<leader>jG` to `super-datatables.nvim` (`analytics.prefer_datatables = true`).

---

## Keymaps

### Global (`<leader>D*`)

| Keymap | Command | Description |
| :--- | :--- | :--- |
| `<leader>Dh` | `:SuperData hub` | Open SuperDatatables Action Hub |
| `<leader>Dv` | `:SuperData open [path]` | Open buffer / file / glob in 2D Table View |
| `<leader>Dg` | `:SuperData dir [dir] [glob]` | Load folder/glob of data files via DuckDB |
| `<leader>Ds` | `:SuperData sql [query]` | Open Live DuckDB SQL Playground |
| `<leader>Dp` | `:SuperData profile` | Run `SUMMARIZE` statistical dataset profile |
| `<leader>Dm` | `:SuperData preview [style]` | Interactive Markdown/ASCII/Unicode table preview |
| `<leader>Dy` | `:SuperData copy [style]` | Copy current buffer/table as Markdown/ASCII table |
| `<leader>Dx` | `:SuperData export [fmt]` | Export CSV / Parquet / JSON / JSONL |
| `<leader>Dw` | `:SuperData save` | Atomically save CoW CSV/TSV cell edits |
| `<leader>Dr` | `:SuperData rainbow` | Toggle Rainbow Colors (Table View & Raw Editor) |
| `<leader>Dz` | `:SuperData zebra` | Toggle Alternating Row Shading (Table & Raw Editor) |
| `<leader>D?` | `:SuperData help [topic]` | Open colorful Help & Shortcuts cheatsheet |

### Inside 2D Table View

| Key | Action |
| :--- | :--- |
| `h`/`j`/`k`/`l`, `<Tab>`/`<S-Tab>` | Navigate cells, rows, and columns |
| `gr` / `gz` / `gm` | Toggle Rainbow Columns / Alternating Rows / Numeric Heatmap |
| `gB` / `gA` | Cycle Border Style (`unicode`/`ascii`/`rounded`/`heavy`) / Toggle ASCII |
| `gp` / `gh` / `gH` / `gc` | Pin column / Hide column / Unhide all / Fuzzy column jump |
| `f` / `fv` / `fx` / `/` / `F` / `<C-f>` | AutoFilter / `==` / `!=` / Global search / Clear filter / Clear all |
| `s` / `S` | Sort Ascending `▲` / Descending `▼` |
| `e` / `u` / `<C-r>` / `w` | Copy-on-Write cell edit / Undo / Redo / Atomic save (CSV/TSV) |
| `U` / `<CR>` / `<BS>` / `d` / `D` / `R` / `K` | `UNNEST` / Drill / Pop / Flatten depth / Root switch / Record Card |
| `gv` / `gs` / `gq` / `gQ` | Frequency histogram / `SUMMARIZE` / Docked SQL bar / SQL Playground |
| `gt` / `ym` / `ya` / `yu` / `X` | Table Export Preview / Yank Markdown, ASCII, Unicode / Export file |

---

## Running Tests

```bash
nvim --headless -u NONE -i NONE --cmd "set noswapfile rtp+=." -c "luafile tests/test_super_datatables_spec.lua" -c "qa!"
```
