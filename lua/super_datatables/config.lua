-- Configuration defaults and setup for super-datatables.nvim

local M = {}

M.defaults = {
  engine = "auto", -- "auto" (DuckDB when available, pure-Lua fallback otherwise) | "duckdb" | "lua"
  duckdb_bin = "duckdb",

  -- Unified visual style options (apply to Table View, SQL table output, and Editor highlights)
  rainbow_columns = true, -- distinct color per column (toggle live with `gr` / `<leader>Dr`)
  zebra_rows = true, -- alternating row background shading (toggle live with `gz` / `<leader>Dz`)
  zebra_columns = true, -- subtle alternating column background tint
  heatmap = false, -- numeric column quantile heatmap (toggle live with `gm`)
  border_style = "unicode", -- "unicode" | "ascii" | "rounded" | "heavy" (cycle with `gB`, toggle ascii with `gA`)
  rainbow_palette = nil, -- optional custom list of hex colors e.g. { "#7aa2f7", "#9ece6a", ... }

  -- 2D Table Viewport & Analytics options
  table = {
    flatten_depth = 2, -- JSON STRUCT dot-flattening depth (adjust live with `d`/`D`)
    min_col_width = 8,
    max_col_width = 36,
    page_size = 30,
    show_footer_stats = true,
    union_by_name = true,
    include_filename = true,
    hive_partitioning = true,
    sql_debounce_ms = 180,
  },

  -- CSV / TSV / DSV parsing options
  csv = {
    comment_char = "#", -- comment line prefix (string, list of strings, or "" to disable)
    auto_detect_delimiter = true,
    default_delimiter = ",",
  },

  -- Raw file editor highlighting (CSV, TSV, JSON, JSONC, JSONL, NDJSON buffers)
  editor = {
    enabled = true,
    rainbow = true, -- rainbow columns in CSV/TSV/JSONL & rainbow keys/brackets in JSON
    zebra_rows = true, -- alternating row background in raw data buffers
    rainbow_palette = nil, -- falls back to top-level rainbow_palette / theme-adapted 10-color palette
  },

  -- Global keymaps
  keymaps = {
    enabled = true,
    prefix = "<leader>D",
  },
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  opts = opts or {}
  local merged = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts)

  -- Cascade top-level visual shorthands into editor unless editor explicitly overrode them
  if opts.rainbow_columns ~= nil and not (opts.editor and opts.editor.rainbow ~= nil) then
    merged.editor.rainbow = opts.rainbow_columns == true
  end
  if opts.zebra_rows ~= nil and not (opts.editor and opts.editor.zebra_rows ~= nil) then
    merged.editor.zebra_rows = opts.zebra_rows == true
  end
  if type(opts.rainbow_palette) == "table" and #opts.rainbow_palette > 0 and not (opts.editor and opts.editor.rainbow_palette ~= nil) then
    merged.editor.rainbow_palette = vim.deepcopy(opts.rainbow_palette)
  end

  M.options = merged
  return M.options
end

function M.get_csv_comment_char()
  local csv = M.options and M.options.csv
  if not csv or csv.comment_char == false or csv.comment_char == nil then
    return ""
  end
  return csv.comment_char
end

return M
