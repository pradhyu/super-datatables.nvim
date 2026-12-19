-- Zero-dependency pure-Lua tabular backend (CSV/TSV/DSV & JSON/JSONL fallback when DuckDB is absent
-- or `engine = "lua"`). Implements the exact same async contract as DuckBackend including CoW editing.

local csv_parser = require("super_datatables.engine.csv_parser")
local views = require("super_datatables.engine.views")

local M = {}

local is_list = vim.islist or vim.tbl_islist

--- Flatten a nested Lua object into dot-notation scalar keys up to max_depth
local function flatten_obj(obj, max_depth, prefix, depth, out)
  out = out or {}
  depth = depth or 0
  for k, v in pairs(obj) do
    local key = prefix and (prefix .. "." .. tostring(k)) or tostring(k)
    if type(v) == "table" and not is_list(v) and depth < max_depth then
      local empty = true
      for _ in pairs(v) do
        empty = false
        break
      end
      if empty then
        out[key] = "{}"
      else
        flatten_obj(v, max_depth, key, depth + 1, out)
      end
    elseif type(v) == "table" then
      local ok, enc = pcall(vim.json.encode, v)
      out[key] = ok and enc or tostring(v)
    elseif v == vim.NIL then
      out[key] = nil
    else
      out[key] = v
    end
  end
  return out
end

--- Parse JSON array, wrapper object containing array, or JSONL/NDJSON text into `{ headers, rows }`
function M.parse_json_text(text, max_depth)
  max_depth = max_depth or 2
  local trimmed = vim.trim(text or "")
  if trimmed == "" then
    return nil, nil, "Empty JSON input"
  end

  local records = {}
  local ok, decoded = pcall(vim.json.decode, trimmed, { luanil = { object = false, array = false } })
  if ok and type(decoded) == "table" then
    if is_list(decoded) then
      records = decoded
    else
      -- Look for a wrapper array of objects (e.g. `{ "claims": [...] }`)
      local found_arr = nil
      for _, v in pairs(decoded) do
        if type(v) == "table" and is_list(v) and #v > 0 and type(v[1]) == "table" then
          found_arr = v
          break
        end
      end
      records = found_arr or { decoded }
    end
  else
    -- Try JSONL / NDJSON line-by-line
    for line in trimmed:gmatch("[^\r\n]+") do
      local tl = vim.trim(line)
      if tl ~= "" then
        local ok_l, dec_l = pcall(vim.json.decode, tl, { luanil = { object = false, array = false } })
        if ok_l and type(dec_l) == "table" then
          records[#records + 1] = dec_l
        end
      end
    end
  end

  if #records == 0 then
    return nil, nil, "No tabular JSON records found"
  end

  local headers = {}
  local seen = {}
  local rows = {}
  for idx, rec in ipairs(records) do
    local flat = type(rec) == "table" and not is_list(rec) and flatten_obj(rec, max_depth) or { value = rec }
    flat._rowid = idx
    for k in pairs(flat) do
      if k ~= "_rowid" and not seen[k] then
        seen[k] = true
        headers[#headers + 1] = k
      end
    end
    rows[idx] = flat
  end
  table.sort(headers)
  return headers, rows, nil
end

local function infer_columns(headers, rows)
  local cols = {}
  for _, h in ipairs(headers) do
    local num_c, int_c, bool_c, nested_c, non_null = 0, 0, 0, 0, 0
    for r = 1, math.min(#rows, 200) do
      local v = rows[r][h]
      if v ~= nil and v ~= vim.NIL and v ~= "" then
        non_null = non_null + 1
        local tv = type(v)
        if tv == "boolean" or v == "true" or v == "false" then
          bool_c = bool_c + 1
        elseif tv == "number" or tonumber(v) ~= nil then
          num_c = num_c + 1
          local n = tonumber(v)
          if n and math.floor(n) == n then
            int_c = int_c + 1
          end
        elseif tv == "string" and ((v:sub(1, 1) == "[" and v:sub(-1) == "]") or (v:sub(1, 1) == "{" and v:sub(-1) == "}")) then
          nested_c = nested_c + 1
        end
      end
    end
    local badge, is_num, is_nested, dtype = "STR", false, false, "VARCHAR"
    if non_null > 0 then
      if nested_c >= non_null * 0.8 then
        badge, is_nested, dtype = "LIST", true, "JSON"
      elseif bool_c == non_null then
        badge, dtype = "BOOL", "BOOLEAN"
      elseif num_c >= non_null * 0.8 then
        is_num = true
        if int_c == num_c then
          badge, dtype = "INT", "BIGINT"
        else
          badge, dtype = "DBL", "DOUBLE"
        end
      end
    end
    cols[#cols + 1] = {
      name = h,
      raw_expr = h,
      dtype = dtype,
      badge = badge,
      is_numeric = is_num,
      is_nested = is_nested,
    }
  end
  return cols
end

local function matches_filter(val, flt, col_meta)
  local is_nil = (val == nil or val == vim.NIL or val == "")
  local sval = is_nil and "" or tostring(val)

  if flt.op == "is_null" then
    return is_nil
  elseif flt.op == "not_null" then
    return not is_nil
  elseif flt.op == "in" then
    for _, v in ipairs(flt.values or {}) do
      if v == "__NULL__" or v == nil or v == vim.NIL then
        if is_nil then
          return true
        end
      elseif not is_nil and sval == tostring(v) then
        return true
      end
    end
    return false
  elseif flt.op == "=" then
    if flt.value == nil or flt.value == vim.NIL then
      return is_nil
    end
    if col_meta and col_meta.is_numeric and tonumber(flt.value) and tonumber(val) then
      return tonumber(val) == tonumber(flt.value)
    end
    return not is_nil and sval == tostring(flt.value)
  elseif flt.op == "!=" then
    if flt.value == nil or flt.value == vim.NIL then
      return not is_nil
    end
    if is_nil then
      return true
    end
    if col_meta and col_meta.is_numeric and tonumber(flt.value) and tonumber(val) then
      return tonumber(val) ~= tonumber(flt.value)
    end
    return sval ~= tostring(flt.value)
  elseif flt.op == ">" or flt.op == ">=" or flt.op == "<" or flt.op == "<=" then
    if is_nil then
      return false
    end
    local n1, n2 = tonumber(val), tonumber(flt.value)
    local a, b = (n1 and n2) and n1 or sval, (n1 and n2) and n2 or tostring(flt.value)
    if flt.op == ">" then return a > b end
    if flt.op == ">=" then return a >= b end
    if flt.op == "<" then return a < b end
    return a <= b
  elseif flt.op == "contains" then
    return not is_nil and sval:lower():find(tostring(flt.value):lower(), 1, true) ~= nil
  elseif flt.op == "regex" then
    local ok, rx = pcall(vim.regex, tostring(flt.value))
    if ok and rx then
      return rx:match_str(sval) ~= nil
    end
    return sval:find(tostring(flt.value)) ~= nil
  end
  return true
end

local LuaBackend = {}
LuaBackend.__index = LuaBackend

function M.new_from_lines(lines, opts)
  opts = opts or {}
  local is_json = opts.format == "json" or opts.format == "jsonl"
  local headers, rows, delim, comments
  if is_json then
    local err
    headers, rows, err = M.parse_json_text(table.concat(lines, "\n"), opts.flatten_depth or 2)
    if not headers then
      return nil, err
    end
    delim = ","
    comments = {}
  else
    local parsed = csv_parser.parse_lines(lines, { delimiter = opts.delimiter })
    headers = parsed.headers
    rows = parsed.rows
    delim = parsed.delim
    comments = parsed.comments
  end

  local cols = infer_columns(headers, rows)
  return setmetatable({
    kind = "lua",
    headers = headers,
    columns = cols,
    rows = rows,
    delim = delim,
    comments = comments,
    editable = not is_json,
    meta = {
      label = opts.label or "[Buffer]",
      orig_path = opts.orig_path,
      format = opts.format or "csv",
      delim = delim,
      comments = comments,
      csv_headers = headers,
      editable = not is_json,
    },
    dirty_cells = {},
    undo_stack = {},
    redo_stack = {},
  }, LuaBackend), nil
end

function LuaBackend:_filtered_rows(state)
  local col_map = {}
  for _, c in ipairs(state.columns or self.columns) do
    col_map[c.name] = c
  end
  local grep_l = (state.grep and vim.trim(state.grep) ~= "") and vim.trim(state.grep):lower() or nil
  local out = {}

  for _, row in ipairs(self.rows) do
    local keep = true
    for cname, flt in pairs(state.filters or {}) do
      if not matches_filter(row[cname], flt, col_map[cname]) then
        keep = false
        break
      end
    end
    if keep and grep_l then
      local hit = false
      for _, c in ipairs(state.columns or self.columns) do
        local v = row[c.name]
        if v ~= nil and tostring(v):lower():find(grep_l, 1, true) then
          hit = true
          break
        end
      end
      keep = hit
    end
    if keep then
      out[#out + 1] = row
    end
  end

  if state.sort_col and state.sort_col ~= "" then
    local scol = state.sort_col
    local desc = state.sort_dir == "DESC"
    local is_num = col_map[scol] and col_map[scol].is_numeric
    table.sort(out, function(a, b)
      local va, vb = a[scol], b[scol]
      if va == nil and vb == nil then return (a._rowid or 0) < (b._rowid or 0) end
      if va == nil then return false end
      if vb == nil then return true end
      if is_num then
        local na, nb = tonumber(va), tonumber(vb)
        if na and nb and na ~= nb then
          return desc and (na > nb) or (na < nb)
        end
      end
      local sa, sb = tostring(va), tostring(vb)
      if sa ~= sb then
        return desc and (sa > sb) or (sa < sb)
      end
      return (a._rowid or 0) < (b._rowid or 0)
    end)
  end
  return out
end

function LuaBackend:build_views(opts, callback)
  vim.schedule(function()
    callback({
      view_name = "lua_data",
      columns = self.columns,
      total_rows = #self.rows,
      flatten_depth = opts and opts.flatten_depth or 2,
      root_array = nil,
    }, nil)
  end)
end

function LuaBackend:query_page(state, callback)
  local t0 = vim.uv.hrtime()
  local filtered = self:_filtered_rows(state)
  local top = math.max(1, state.top_row or 1)
  local limit = state.page_size or 30
  local page = {}
  for i = top, math.min(#filtered, top + limit - 1) do
    page[#page + 1] = filtered[i]
  end
  local ms = (vim.uv.hrtime() - t0) / 1e6
  vim.schedule(function()
    callback({
      rows = page,
      filtered_rows = #filtered,
      elapsed_ms = ms,
    }, nil)
  end)
end

function LuaBackend:column_stats(col_meta, state, callback)
  local filtered = self:_filtered_rows(state)
  local total = #filtered
  local non_null = 0
  local distinct_set = {}
  local distinct_cnt = 0
  local nums = {}
  local sum_val = 0

  for _, r in ipairs(filtered) do
    local v = r[col_meta.name]
    if v ~= nil and v ~= vim.NIL and v ~= "" then
      non_null = non_null + 1
      local k = tostring(v)
      if not distinct_set[k] then
        distinct_set[k] = true
        distinct_cnt = distinct_cnt + 1
      end
      if col_meta.is_numeric then
        local n = tonumber(v)
        if n then
          nums[#nums + 1] = n
          sum_val = sum_val + n
        end
      end
    end
  end

  local out = { total = total, non_null = non_null, distinct_cnt = distinct_cnt }
  if col_meta.is_numeric and #nums > 0 then
    table.sort(nums)
    local mid = math.floor((#nums + 1) / 2)
    out.sum_val = sum_val
    out.avg_val = sum_val / #nums
    out.med_val = (#nums % 2 == 1) and nums[mid] or ((nums[mid] + nums[mid + 1]) / 2)
    out.min_val = nums[1]
    out.max_val = nums[#nums]
  end

  vim.schedule(function()
    callback(out, nil)
  end)
end

function LuaBackend:value_frequencies(col_meta, state, limit, callback)
  local filtered = self:_filtered_rows(state)
  local counts = {}
  local order = {}
  for _, r in ipairs(filtered) do
    local v = r[col_meta.name]
    local key = (v == nil or v == vim.NIL or v == "") and "__NULL__" or tostring(v)
    if not counts[key] then
      counts[key] = 0
      order[#order + 1] = key
    end
    counts[key] = counts[key] + 1
  end
  table.sort(order, function(a, b)
    if counts[a] ~= counts[b] then
      return counts[a] > counts[b]
    end
    return a < b
  end)
  local out = {}
  for i = 1, math.min(#order, limit or 100) do
    local k = order[i]
    out[#out + 1] = { val = (k == "__NULL__") and vim.NIL or k, cnt = counts[k] }
  end
  vim.schedule(function()
    callback(out, nil)
  end)
end

function LuaBackend:summarize(state, callback)
  local t0 = vim.uv.hrtime()
  local filtered = self:_filtered_rows(state)
  local summary = {}
  for _, col in ipairs(state.columns or self.columns) do
    local total = #filtered
    local non_null = 0
    local distinct_set = {}
    local distinct_cnt = 0
    local nums = {}
    local sum_v = 0
    local min_s, max_s = nil, nil
    for _, r in ipairs(filtered) do
      local v = r[col.name]
      if v ~= nil and v ~= vim.NIL and v ~= "" then
        non_null = non_null + 1
        local s = tostring(v)
        if not distinct_set[s] then
          distinct_set[s] = true
          distinct_cnt = distinct_cnt + 1
        end
        if not min_s or s < min_s then min_s = s end
        if not max_s or s > max_s then max_s = s end
        if col.is_numeric and tonumber(v) then
          local n = tonumber(v)
          nums[#nums + 1] = n
          sum_v = sum_v + n
        end
      end
    end
    table.sort(nums)
    local null_pct = total > 0 and string.format("%.1f%%", ((total - non_null) * 100.0) / total) or "0.0%"
    summary[#summary + 1] = {
      column_name = col.name,
      column_type = col.dtype,
      count = total,
      approx_unique = distinct_cnt,
      null_percentage = null_pct,
      min = #nums > 0 and nums[1] or min_s,
      max = #nums > 0 and nums[#nums] or max_s,
      avg = #nums > 0 and (sum_v / #nums) or nil,
      q50 = #nums > 0 and nums[math.floor((#nums + 1) / 2)] or nil,
    }
  end
  local ms = (vim.uv.hrtime() - t0) / 1e6
  vim.schedule(function()
    callback(summary, nil, ms)
  end)
end

function LuaBackend:apply_inline_sql(_, _, callback)
  vim.schedule(function()
    callback(nil, "SQL queries require the DuckDB CLI (install `duckdb` or set `engine = 'auto'`)")
  end)
end

function LuaBackend:export(format, out_path, state, callback)
  local filtered = self:_filtered_rows(state)
  local fmt = (format or "csv"):lower()
  if fmt == "parquet" then
    callback(false, "Parquet export requires the DuckDB CLI")
    return
  end
  local full = vim.fn.fnamemodify(out_path, ":p")
  if fmt == "json" or fmt == "jsonl" then
    local clean = {}
    for _, r in ipairs(filtered) do
      local obj = {}
      for _, c in ipairs(state.columns or self.columns) do
        obj[c.name] = r[c.name]
      end
      clean[#clean + 1] = obj
    end
    local lines
    if fmt == "jsonl" then
      lines = {}
      for _, obj in ipairs(clean) do
        lines[#lines + 1] = vim.json.encode(obj)
      end
    else
      lines = { vim.json.encode(clean) }
    end
    local ok, err = pcall(vim.fn.writefile, lines, full)
    callback(ok, ok and nil or tostring(err), 0)
    return
  end
  local ok, err = csv_parser.write_csv_atomic(full, self.headers, filtered, { delim = self.delim })
  callback(ok, err, 0)
end

function LuaBackend:update_cell(rowid, col_name, new_val, _, callback)
  for _, row in ipairs(self.rows) do
    if row._rowid == rowid then
      row[col_name] = (new_val ~= "" and new_val ~= nil) and new_val or nil
      self.dirty_cells[rowid] = self.dirty_cells[rowid] or {}
      self.dirty_cells[rowid][col_name] = true
      vim.schedule(function()
        callback(true, nil)
      end)
      return
    end
  end
  vim.schedule(function()
    callback(false, "Row not found: " .. tostring(rowid))
  end)
end

function LuaBackend:is_dirty(rowid, col_name)
  return self.dirty_cells[rowid] ~= nil and self.dirty_cells[rowid][col_name] == true
end

function LuaBackend:dirty_count()
  local n = 0
  for _, cols in pairs(self.dirty_cells) do
    for _ in pairs(cols) do
      n = n + 1
    end
  end
  return n
end

function LuaBackend:save_edits(filepath, callback)
  local target = filepath or (self.meta and self.meta.orig_path)
  if not target or target == "" then
    callback(false, "No destination file path")
    return
  end
  local ok, err = csv_parser.write_csv_atomic(target, self.headers, self.rows, {
    delim = self.delim,
    comments = self.comments,
  })
  if ok then
    self.dirty_cells = {}
  end
  callback(ok, err)
end

function LuaBackend:close()
  -- Nothing to terminate for pure-Lua backend
end

return M
