-- Unified multi-format source loader (CSV, TSV, DSV, JSON, JSONL/NDJSON, Parquet, .gz, dirs/globs, buffers).
-- Prefers persistent DuckDB engine when available; automatically falls back to pure-Lua backend for CSV/TSV/JSON/JSONL.

local config = require("super_datatables.config")
local duckdb = require("super_datatables.engine.duckdb")
local views = require("super_datatables.engine.views")
local csv_parser = require("super_datatables.engine.csv_parser")
local lua_backend = require("super_datatables.engine.lua_backend")

local M = {}

local DATA_EXTS = {
  csv = "csv",
  tsv = "csv",
  dsv = "csv",
  json = "json",
  jsonl = "jsonl",
  ndjson = "jsonl",
  parquet = "parquet",
  pq = "parquet",
}

function M.detect_format(path, ft)
  local lower = (path or ""):lower()
  if lower:match("%.csv%.gz$") or lower:match("%.tsv%.gz$") then return "csv" end
  if lower:match("%.json%.gz$") then return "json" end
  if lower:match("%.jsonl%.gz$") or lower:match("%.ndjson%.gz$") then return "jsonl" end
  local ext = lower:match("%.([^%.]+)$")
  if ext and DATA_EXTS[ext] then
    return DATA_EXTS[ext]
  end
  ft = (ft or ""):lower()
  if ft == "csv" or ft == "tsv" then return "csv" end
  if ft == "json" or ft == "jsonc" then return "json" end
  if ft == "jsonl" or ft == "ndjson" then return "jsonl" end
  return "csv"
end

function M.should_use_duckdb(fmt)
  local pref = (config.options and config.options.engine) or "auto"
  if pref == "lua" then
    return false
  end
  if pref == "duckdb" then
    return duckdb.is_available()
  end
  if fmt == "parquet" then
    return duckdb.is_available()
  end
  return duckdb.is_available()
end

--- Pure-Lua recursive directory scan for supported data files (CSV/TSV/JSON/JSONL/Parquet/.gz)
function M.scan_directory(root_dir, opts)
  opts = opts or {}
  local max_files = opts.max_files or 2000
  local glob_rx = opts.pattern and vim.fn.glob2regpat(opts.pattern) or nil
  local files = {}

  local function is_data_file(name)
    local lower = name:lower()
    if lower:match("%.csv%.gz$") or lower:match("%.tsv%.gz$") or lower:match("%.json%.gz$")
      or lower:match("%.jsonl%.gz$") or lower:match("%.ndjson%.gz$") then
      return true
    end
    local ext = lower:match("%.([^%.]+)$")
    return ext ~= nil and DATA_EXTS[ext] ~= nil
  end

  local function walk(dir)
    if #files >= max_files then
      return
    end
    local handle = vim.uv.fs_scandir(dir)
    if not handle then
      return
    end
    while #files < max_files do
      local name, ftype = vim.uv.fs_scandir_next(handle)
      if not name then
        break
      end
      if name:sub(1, 1) ~= "." and name ~= "node_modules" then
        local full = dir .. "/" .. name
        if ftype == "directory" then
          walk(full)
        elseif ftype == "file" or ftype == "link" then
          local ok_match = glob_rx and (vim.fn.match(name, glob_rx) >= 0 or vim.fn.match(full, glob_rx) >= 0) or is_data_file(name)
          if ok_match then
            files[#files + 1] = full
          end
        end
      end
    end
  end

  local abs = vim.fn.fnamemodify(root_dir, ":p"):gsub("/+$", "")
  walk(abs)
  table.sort(files)
  return files
end

local function quote_spec(source_spec)
  if type(source_spec) == "table" then
    local q = {}
    for _, f in ipairs(source_spec) do
      q[#q + 1] = duckdb.sql_str(f)
    end
    return "[" .. table.concat(q, ", ") .. "]"
  end
  return duckdb.sql_str(source_spec)
end

local function build_duckdb_read_expr(fmt, source_spec, opts)
  opts = opts or {}
  local tbl_cfg = config.options.table or {}
  local args = { quote_spec(source_spec) }

  if fmt == "parquet" then
    if opts.multi_file then
      if tbl_cfg.union_by_name ~= false then args[#args + 1] = "union_by_name = true" end
      if tbl_cfg.include_filename ~= false then args[#args + 1] = "filename = true" end
      if tbl_cfg.hive_partitioning ~= false then args[#args + 1] = "hive_partitioning = true" end
    end
    return "read_parquet(" .. table.concat(args, ", ") .. ")"
  elseif fmt == "json" or fmt == "jsonl" then
    args[#args + 1] = "maximum_object_size = 134217728"
    if opts.multi_file then
      if tbl_cfg.union_by_name ~= false then args[#args + 1] = "union_by_name = true" end
      if tbl_cfg.include_filename ~= false then args[#args + 1] = "filename = true" end
      if tbl_cfg.hive_partitioning ~= false then args[#args + 1] = "hive_partitioning = true" end
    end
    return "read_json_auto(" .. table.concat(args, ", ") .. ")"
  else
    -- CSV / TSV / DSV
    local cchar = config.get_csv_comment_char()
    if type(cchar) == "table" then
      cchar = cchar[1] or ""
    end
    if type(cchar) == "string" and #cchar == 1 then
      args[#args + 1] = "comment = " .. duckdb.sql_str(cchar)
    end
    if opts.multi_file then
      if tbl_cfg.union_by_name ~= false then args[#args + 1] = "union_by_name = true" end
      if tbl_cfg.include_filename ~= false then args[#args + 1] = "filename = true" end
      if tbl_cfg.hive_partitioning ~= false then args[#args + 1] = "hive_partitioning = true" end
    end
    return "read_csv_auto(" .. table.concat(args, ", ") .. ")"
  end
end

local function detect_json_roots(session, callback)
  session:query("DESCRIBE raw_data", function(desc_res)
    if desc_res.error or not desc_res.rows then
      callback({ row_count = 0, columns = {}, array_roots = {}, default_root = nil, has_filename = false })
      return
    end
    local cols = desc_res.rows
    session:query("SELECT COUNT(*) AS cnt FROM raw_data", function(cnt_res)
      local row_count = (cnt_res.rows and cnt_res.rows[1] and tonumber(cnt_res.rows[1].cnt)) or 0
      local array_roots = {}
      local has_filename = false
      for _, c in ipairs(cols) do
        local cname = c.column_name
        local ctype = tostring(c.column_type or "")
        if cname == "filename" then
          has_filename = true
        elseif ctype:match("^STRUCT%(.+%)%[%]$") or ctype:match("^JSON%[%]$") then
          array_roots[#array_roots + 1] = { name = cname, column_type = ctype }
        end
      end

      local default_root = nil
      if #array_roots > 0 and row_count <= 20 then
        local non_meta = 0
        for _, c in ipairs(cols) do
          if c.column_name ~= "filename" and c.column_name ~= "$schema" and c.column_name ~= "_dt_rowid" then
            non_meta = non_meta + 1
          end
        end
        if row_count == 1 or non_meta <= #array_roots + 3 then
          default_root = array_roots[1].name
        end
      end

      callback({
        row_count = row_count,
        columns = cols,
        array_roots = array_roots,
        default_root = default_root,
        has_filename = has_filename,
      })
    end)
  end)
end

local function extract_csv_meta(filepath)
  local ok, raw_lines = pcall(vim.fn.readfile, filepath, "", 50000)
  if not ok or not raw_lines then
    return ",", {}, nil
  end
  local comments = {}
  local header_line = nil
  local row_idx = 0
  for lnum, raw in ipairs(raw_lines) do
    local clean = raw:gsub("\r$", "")
    if csv_parser.is_comment_line(clean) then
      comments[#comments + 1] = { line_num = lnum, text = clean, before_header = (header_line == nil), after_rowid = row_idx }
    elseif clean ~= "" then
      if not header_line then
        header_line = clean
      else
        row_idx = row_idx + 1
      end
    end
  end
  local delim = csv_parser.detect_delimiter(header_line or "")
  local headers = header_line and csv_parser.parse_line(header_line, delim) or nil
  return delim, comments, headers
end

--- Load a Neovim buffer into a DuckDB or pure-Lua backend
function M.load_buffer(bufnr, callback)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local filepath = vim.api.nvim_buf_get_name(bufnr)
  local ft = vim.bo[bufnr].filetype or ""
  local fmt = M.detect_format(filepath, ft)
  local label = filepath ~= "" and vim.fn.fnamemodify(filepath, ":t") or "[Buffer]"

  if not M.should_use_duckdb(fmt) then
    if fmt == "parquet" then
      callback(nil, nil, "Parquet files require the DuckDB CLI (`duckdb` on $PATH)")
      return
    end
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local backend, err = lua_backend.new_from_lines(lines, {
      format = fmt,
      label = label,
      orig_path = filepath ~= "" and filepath or nil,
      flatten_depth = (config.options.table and config.options.table.flatten_depth) or 2,
    })
    if not backend then
      callback(nil, nil, err)
      return
    end
    callback(backend, {
      kind = "buffer",
      format = fmt,
      label = label,
      path = filepath,
      orig_path = filepath ~= "" and filepath or nil,
      editable = backend.editable,
      elapsed_ms = 0,
      info = { row_count = #backend.rows, array_roots = {}, default_root = nil, has_filename = false },
    }, nil)
    return
  end

  local session, serr = duckdb.new_session()
  if not session then
    callback(nil, nil, serr)
    return
  end

  local modified = vim.bo[bufnr].modified
  local target_path = filepath
  if filepath == "" or modified or vim.fn.filereadable(filepath) ~= 1 then
    local ext = (fmt == "jsonl" and ".jsonl") or (fmt == "json" and ".json") or ".csv"
    local tmp = vim.fn.tempname() .. ext
    vim.fn.writefile(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), tmp)
    session:register_temp_file(tmp)
    target_path = tmp
  end

  local editable = (fmt == "csv")
  local delim, comments, csv_headers = ",", {}, nil
  if editable then
    delim, comments, csv_headers = extract_csv_meta(target_path)
  end

  local expr = build_duckdb_read_expr(fmt, target_path, { multi_file = false })
  local sql = editable
    and ("CREATE OR REPLACE TABLE raw_data AS SELECT row_number() OVER () AS _dt_rowid, * FROM " .. expr)
    or ("CREATE OR REPLACE TABLE raw_data AS SELECT * FROM " .. expr)

  session:query(sql, function(res)
    if res.error then
      session:close()
      callback(nil, nil, res.error)
      return
    end
    detect_json_roots(session, function(info)
      local meta = {
        kind = "buffer",
        format = fmt,
        label = label,
        path = target_path,
        orig_path = filepath ~= "" and filepath or nil,
        file_count = 1,
        multi_file = false,
        editable = editable,
        has_rowid = editable,
        delim = delim,
        comments = comments,
        csv_headers = csv_headers,
        elapsed_ms = res.elapsed_ms,
        info = info,
      }
      callback(views.new_duckdb_backend(session, meta), meta, nil)
    end)
  end)
end

--- Load a file, directory, or glob pattern into DuckDB (or pure-Lua fallback for single CSV/JSON)
function M.load_path_or_glob(target, opts)
  opts = opts or {}
  local callback = opts.callback
  local expanded = vim.fn.expand(target)
  local is_glob = expanded:find("[%*%?%[]") ~= nil

  local source_spec, multi_file, file_count, label, fmt
  if is_glob then
    source_spec = expanded
    multi_file = true
    file_count = -1
    label = vim.fn.fnamemodify(expanded, ":~:.")
    fmt = M.detect_format(expanded)
  elseif vim.fn.isdirectory(expanded) == 1 then
    local files = M.scan_directory(expanded, { pattern = opts.pattern })
    if #files == 0 then
      callback(nil, nil, "No CSV / TSV / JSON / JSONL / Parquet files found in: " .. expanded)
      return
    end
    source_spec = files
    multi_file = true
    file_count = #files
    label = string.format("%s (%d file%s)", vim.fn.fnamemodify(expanded, ":t"), #files, #files == 1 and "" or "s")
    fmt = M.detect_format(files[1])
  elseif vim.fn.filereadable(expanded) == 1 then
    source_spec = vim.fn.fnamemodify(expanded, ":p")
    multi_file = false
    file_count = 1
    label = vim.fn.fnamemodify(expanded, ":t")
    fmt = M.detect_format(source_spec)
  else
    callback(nil, nil, "Path not found: " .. expanded)
    return
  end

  if not M.should_use_duckdb(fmt) then
    if multi_file or fmt == "parquet" then
      callback(nil, nil, "Multi-file folders/globs and Parquet files require the DuckDB CLI (`duckdb` on $PATH)")
      return
    end
    local lines = vim.fn.readfile(source_spec)
    local backend, err = lua_backend.new_from_lines(lines, {
      format = fmt,
      label = label,
      orig_path = source_spec,
      flatten_depth = (config.options.table and config.options.table.flatten_depth) or 2,
    })
    if not backend then
      callback(nil, nil, err)
      return
    end
    callback(backend, {
      kind = "file",
      format = fmt,
      label = label,
      path = source_spec,
      orig_path = source_spec,
      file_count = 1,
      multi_file = false,
      editable = backend.editable,
      elapsed_ms = 0,
      info = { row_count = #backend.rows, array_roots = {}, default_root = nil, has_filename = false },
    }, nil)
    return
  end

  local session, serr = duckdb.new_session()
  if not session then
    callback(nil, nil, serr)
    return
  end

  local editable = (not multi_file) and (fmt == "csv")
  local delim, comments, csv_headers = ",", {}, nil
  if editable then
    delim, comments, csv_headers = extract_csv_meta(source_spec)
  end

  local expr = build_duckdb_read_expr(fmt, source_spec, { multi_file = multi_file })
  local sql = editable
    and ("CREATE OR REPLACE TABLE raw_data AS SELECT row_number() OVER () AS _dt_rowid, * FROM " .. expr)
    or ("CREATE OR REPLACE TABLE raw_data AS SELECT * FROM " .. expr)

  session:query(sql, function(res)
    if res.error then
      session:close()
      callback(nil, nil, res.error)
      return
    end
    detect_json_roots(session, function(info)
      local meta = {
        kind = multi_file and "folder" or "file",
        format = fmt,
        label = label,
        path = source_spec,
        orig_path = (not multi_file) and source_spec or nil,
        file_count = file_count,
        multi_file = multi_file,
        editable = editable,
        has_rowid = editable,
        delim = delim,
        comments = comments,
        csv_headers = csv_headers,
        elapsed_ms = res.elapsed_ms,
        info = info,
      }
      callback(views.new_duckdb_backend(session, meta), meta, nil)
    end)
  end)
end

return M
