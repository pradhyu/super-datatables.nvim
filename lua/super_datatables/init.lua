-- super-datatables.nvim — Unified 2D Data Tables & DuckDB Analytics for Neovim (>= 0.10)
-- Supports CSV, TSV, DSV, JSON, JSONL/NDJSON, Parquet, .gz, and multi-file folders/globs.

local config = require("super_datatables.config")
local highlights = require("super_datatables.highlights")
local duckdb = require("super_datatables.engine.duckdb")
local sources = require("super_datatables.engine.sources")
local views = require("super_datatables.engine.views")
local csv_parser = require("super_datatables.engine.csv_parser")
local lua_backend = require("super_datatables.engine.lua_backend")
local exporter = require("super_datatables.engine.exporter")
local table_ui = require("super_datatables.ui.table_view")
local editor_hl = require("super_datatables.ui.editor_hl")
local modals = require("super_datatables.ui.modals")
local sql_ui = require("super_datatables.ui.sql_playground")
local help_ui = require("super_datatables.ui.help")

local M = {}

M._initialized = false

--- Open the current buffer (or optional file / directory / glob / JSON root) in the 2D Table View.
function M.open(target)
  if target and vim.trim(target) ~= "" then
    local t = vim.trim(target)
    if vim.fn.filereadable(vim.fn.expand(t)) == 1 or vim.fn.isdirectory(vim.fn.expand(t)) == 1 or t:find("[%*%?%[]") then
      return table_ui.open_path_or_glob(t)
    end
    return table_ui.open_buffer(vim.api.nvim_get_current_buf(), t)
  end
  return table_ui.open_buffer(vim.api.nvim_get_current_buf())
end

M.table = M.open

--- Load a folder (recursive CSV/TSV/JSON/JSONL/Parquet/.gz) or glob pattern into DuckDB Table View.
function M.dir(target, pattern)
  if target and vim.trim(target) ~= "" then
    return table_ui.open_path_or_glob(vim.trim(target), pattern)
  end
  vim.ui.input({ prompt = "Directory or glob for DataTables analytics: ", default = vim.fn.getcwd(), completion = "dir" }, function(input)
    if input and vim.trim(input) ~= "" then
      table_ui.open_path_or_glob(vim.trim(input), pattern)
    end
  end)
  return true
end

--- Open Live DuckDB SQL Analytics Playground.
function M.sql(initial_query)
  local active = table_ui.get_active_state()
  if active and active.backend and active.backend.kind == "duckdb" then
    local names = {}
    for _, c in ipairs(active.columns) do names[#names + 1] = c.name end
    sql_ui.open_with_session(active.backend.session, {
      initial_sql = initial_query,
      col_hint = table.concat(names, ", "),
    })
    return true
  end
  return sql_ui.open_for_buffer(vim.api.nvim_get_current_buf(), initial_query)
end

--- Run SUMMARIZE dataset statistical profile on current buffer or active table view.
function M.profile(bufnr)
  return table_ui.profile_current(bufnr)
end

--- Open interactive Markdown/ASCII/Unicode table preview float.
function M.preview(style, bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local active = table_ui.get_active_state(bufnr)
  if active then
    return modals.open_table_preview(function(opts)
      return exporter.from_table_state(active, opts)
    end, style or "markdown")
  end
  return modals.open_table_preview(function(opts)
    return exporter.from_buffer(bufnr, opts)
  end, style or "markdown")
end

--- Copy current buffer or active table view to clipboard in requested text style.
function M.copy(style, bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local s = (style and style ~= "") and style:lower() or "markdown"
  local active = table_ui.get_active_state(bufnr)
  local txt, err
  if active then
    txt = exporter.from_table_state(active, { style = s })
  else
    txt, err = exporter.from_buffer(bufnr, { style = s })
  end
  if not txt then
    vim.notify("super-datatables: Copy failed: " .. tostring(err), vim.log.levels.ERROR)
    return nil
  end
  vim.fn.setreg("+", txt)
  vim.fn.setreg('"', txt)
  vim.notify("super-datatables: Copied " .. s:upper() .. " table to clipboard.", vim.log.levels.INFO)
  return txt
end

--- Export current buffer or active table to CSV / Parquet / JSON / JSONL.
function M.export(format, out_path)
  local active = table_ui.get_active_state()
  local fmt = (format and format ~= "") and format:lower() or "csv"

  local function do_export(backend, state, cleanup)
    local function run(path)
      local p = vim.fn.expand(vim.trim(path))
      backend:export(fmt, p, state, function(ok, err)
        if cleanup then backend:close() end
        if not ok then
          vim.notify("super-datatables: Export failed: " .. tostring(err), vim.log.levels.ERROR)
        else
          vim.notify("super-datatables: Exported (" .. fmt:upper() .. ") to " .. p, vim.log.levels.INFO)
        end
      end)
    end
    if out_path and vim.trim(out_path) ~= "" then
      run(out_path)
    else
      vim.ui.input({ prompt = "Export " .. fmt:upper() .. " path: ", default = vim.fn.expand("%:r") .. "." .. fmt, completion = "file" }, function(input)
        if input and vim.trim(input) ~= "" then
          run(input)
        elseif cleanup then
          backend:close()
        end
      end)
    end
  end

  if active then
    do_export(active.backend, active, false)
    return true
  end

  sources.load_buffer(vim.api.nvim_get_current_buf(), function(backend, meta, err)
    if err or not backend then
      vim.notify("super-datatables: " .. tostring(err), vim.log.levels.ERROR)
      return
    end
    backend:build_views({
      root_array = meta.info and meta.info.default_root,
      has_filename = meta.info and meta.info.has_filename,
      flatten_depth = (config.options.table and config.options.table.flatten_depth) or 2,
    }, function(vinfo, verr)
      if verr then
        backend:close()
        vim.notify("super-datatables: " .. tostring(verr), vim.log.levels.ERROR)
        return
      end
      do_export(backend, { filters = {}, grep = nil, columns = vinfo.columns }, true)
    end)
  end)
  return true
end

function M.save(out_path)
  return table_ui.save_edits(vim.api.nvim_get_current_buf(), out_path)
end

function M.toggle_rainbow(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if table_ui.get_active_state(bufnr) then
    return table_ui.toggle_rainbow_columns(bufnr)
  end
  return editor_hl.toggle_rainbow(bufnr)
end

function M.toggle_zebra_rows(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if table_ui.get_active_state(bufnr) then
    return table_ui.toggle_zebra_rows(bufnr)
  end
  return editor_hl.toggle_zebra_rows(bufnr)
end

function M.toggle_heatmap(bufnr)
  return table_ui.toggle_heatmap(bufnr)
end

function M.cycle_border_style(bufnr)
  return table_ui.cycle_border_style(bufnr)
end

function M.help(topic)
  return help_ui.open(topic or "global")
end

function M.hub()
  local items = {
    { label = "󰓫  Open 2D DataTable View (CSV / TSV / JSON / JSONL / Parquet)", fn = function() M.open() end },
    { label = "󰉋  Folder / Glob Data Analytics (DuckDB)", fn = function() M.dir() end },
    { label = "󰆼  Live DuckDB SQL Analytics Playground", fn = function() M.sql() end },
    { label = "📊 Dataset SUMMARIZE Profile", fn = function() M.profile() end },
    { label = "🔤 Preview Markdown / ASCII / Unicode Table", fn = function() M.preview("markdown") end },
    { label = "📋 Copy as Markdown Table", fn = function() M.copy("markdown") end },
    { label = "📋 Copy as ASCII Table", fn = function() M.copy("ascii") end },
    { label = "󰈇  Export Dataset (CSV / Parquet / JSON / JSONL)", fn = function() M.export("csv") end },
    { label = "🌈 Toggle Rainbow Columns (Table & Raw Editor)", fn = function() M.toggle_rainbow() end },
    { label = "▤  Toggle Alternating Row Shading (Table & Raw Editor)", fn = function() M.toggle_zebra_rows() end },
    { label = "❓ Help & Shortcuts Cheatsheet (?)", fn = function() M.help("global") end },
  }
  vim.ui.select(items, { prompt = "SuperDatatables Actions", format_item = function(it) return it.label end }, function(choice)
    if choice and choice.fn then choice.fn() end
  end)
end

function M.reload()
  for name in pairs(package.loaded) do
    if name:match("^super_datatables") then
      package.loaded[name] = nil
    end
  end
  vim.g.loaded_super_datatables = nil
  pcall(vim.cmd, "runtime plugin/super_datatables.lua")
  local fresh = require("super_datatables")
  fresh.setup(config.options)
  vim.notify("super-datatables: Hot-reloaded plugin modules & commands.", vim.log.levels.INFO)
  return fresh
end

local function register_keymaps()
  if config.options.keymaps.enabled == false then
    return
  end
  local p = config.options.keymaps.prefix or "<leader>D"
  local maps = {
    { p .. "h", function() M.hub() end, "DataTables: Action Hub" },
    { p .. "v", function() M.open() end, "DataTables: Open 2D Table View" },
    { p .. "g", function() M.dir() end, "DataTables: Folder / Glob Analytics" },
    { p .. "s", function() M.sql() end, "DataTables: Live DuckDB SQL Playground" },
    { p .. "p", function() M.profile() end, "DataTables: Dataset SUMMARIZE Profile" },
    { p .. "m", function() M.preview("markdown") end, "DataTables: Preview Markdown/ASCII Table" },
    { p .. "y", function() M.copy("markdown") end, "DataTables: Copy Markdown Table" },
    { p .. "x", function() M.export("csv") end, "DataTables: Export CSV / Parquet / JSON" },
    { p .. "w", function() M.save() end, "DataTables: Save CoW CSV/TSV Edits" },
    { p .. "r", function() M.toggle_rainbow() end, "DataTables: Toggle Rainbow Colors (Table / Editor)" },
    { p .. "z", function() M.toggle_zebra_rows() end, "DataTables: Toggle Alternating Row Shading (Table / Editor)" },
    { p .. "?", function() M.help("global") end, "DataTables: Help & Shortcuts Cheatsheet" },
  }
  for _, m in ipairs(maps) do
    vim.keymap.set("n", m[1], m[2], { silent = true, desc = m[3] })
  end
end

function M.setup(opts)
  config.setup(opts)
  highlights.setup()
  editor_hl.attach()
  register_keymaps()
  M._initialized = true
  return M
end

-- Expose submodules for programmatic use & testing
M.config = config
M.highlights = highlights
M.duckdb = duckdb
M.sources = sources
M.views = views
M.csv_parser = csv_parser
M.lua_backend = lua_backend
M.exporter = exporter
M.table_view = table_ui
M.editor_hl = editor_hl
M.modals = modals
M.sql_playground = sql_ui
M.help_ui = help_ui

return M
