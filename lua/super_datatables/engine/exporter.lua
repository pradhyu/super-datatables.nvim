-- Multi-style formatted text table generator (Markdown, ASCII, Unicode, Rounded, Grid, Simple)
-- Works from active table state, raw CSV/TSV/JSON buffers, file paths, or Lua tables.

local csv_parser = require("super_datatables.engine.csv_parser")

local M = {}

local STYLES = {
  markdown = {
    top = nil,
    header_sep = nil,
    row_sep = nil,
    bot = nil,
    vsep = "|",
    outer_vsep = true,
    is_markdown = true,
  },
  ascii = {
    top = { left = "+", mid = "+", right = "+", fill = "-" },
    header_sep = { left = "+", mid = "+", right = "+", fill = "-" },
    row_sep = nil,
    bot = { left = "+", mid = "+", right = "+", fill = "-" },
    vsep = "|",
    outer_vsep = true,
  },
  unicode = {
    top = { left = "┌", mid = "┬", right = "┐", fill = "─" },
    header_sep = { left = "├", mid = "┼", right = "┤", fill = "─" },
    row_sep = nil,
    bot = { left = "└", mid = "┴", right = "┘", fill = "─" },
    vsep = "│",
    outer_vsep = true,
  },
  rounded = {
    top = { left = "╭", mid = "┬", right = "╮", fill = "─" },
    header_sep = { left = "├", mid = "┼", right = "┤", fill = "─" },
    row_sep = nil,
    bot = { left = "╰", mid = "┴", right = "╯", fill = "─" },
    vsep = "│",
    outer_vsep = true,
  },
  grid = {
    top = { left = "+", mid = "+", right = "+", fill = "-" },
    header_sep = { left = "+", mid = "+", right = "+", fill = "=" },
    row_sep = { left = "+", mid = "+", right = "+", fill = "-" },
    bot = { left = "+", mid = "+", right = "+", fill = "-" },
    vsep = "|",
    outer_vsep = true,
  },
  simple = {
    top = nil,
    header_sep = nil,
    row_sep = nil,
    bot = nil,
    vsep = "  ",
    outer_vsep = false,
    is_simple = true,
  },
}

M.STYLE_ORDER = { "markdown", "ascii", "unicode", "rounded", "grid", "simple" }

local function format_val(val)
  if val == nil or val == vim.NIL then
    return ""
  end
  if type(val) == "table" then
    local ok, enc = pcall(vim.json.encode, val)
    if ok and enc then
      return (enc:gsub("[\r\n\t]", " "))
    end
  end
  return (tostring(val):gsub("[\r\n\t]", " "))
end

local function infer_numeric(rows, col_idx)
  local nums, total = 0, 0
  for r = 1, math.min(#rows, 100) do
    local v = rows[r] and rows[r][col_idx]
    if v ~= nil and v ~= "" then
      total = total + 1
      local clean = tostring(v):gsub("^[%$€£]", ""):gsub(",", "")
      if tonumber(clean) ~= nil then
        nums = nums + 1
      end
    end
  end
  return total > 0 and (nums / total >= 0.7)
end

local function pad_cell(str, width, align_right, max_w)
  str = str or ""
  local dw = vim.fn.strdisplaywidth(str)
  if max_w and dw > max_w then
    if max_w <= 1 then
      str = "…"
      dw = 1
    else
      local out = ""
      local n = vim.fn.strchars(str)
      for i = 0, n - 1 do
        local ch = vim.fn.strcharpart(str, i, 1)
        if vim.fn.strdisplaywidth(out .. ch) > max_w - 1 then
          break
        end
        out = out .. ch
      end
      str = out .. "…"
      dw = vim.fn.strdisplaywidth(str)
    end
  end
  local pad = math.max(0, width - dw)
  if align_right then
    return string.rep(" ", pad) .. str
  end
  return str .. string.rep(" ", pad)
end

local function border_line(spec, widths, outer)
  local parts = {}
  if outer then
    parts[#parts + 1] = spec.left
  end
  for idx, w in ipairs(widths) do
    parts[#parts + 1] = string.rep(spec.fill, w + 2)
    if idx < #widths then
      parts[#parts + 1] = spec.mid
    end
  end
  if outer then
    parts[#parts + 1] = spec.right
  end
  return table.concat(parts)
end

--- Generate formatted text table from `{ headers, rows }` (rows as array of cell arrays)
function M.generate_table(headers, rows, opts)
  opts = opts or {}
  local style = STYLES[(opts.style or "markdown"):lower()] or STYLES.markdown
  headers = headers or {}
  rows = rows or {}
  local num_cols = #headers
  if num_cols == 0 then
    return opts.as_lines and { "(Empty Table)" } or "(Empty Table)"
  end

  local eff_headers = vim.deepcopy(headers)
  local eff_rows = {}
  local max_rows = opts.max_rows or #rows
  for r = 1, math.min(#rows, max_rows) do
    local src = rows[r] or {}
    local copy = {}
    for c = 1, num_cols do
      copy[c] = format_val(src[c])
    end
    eff_rows[r] = copy
  end

  local min_w = opts.min_col_width or 3
  local max_w = opts.max_col_width
  local col_widths = {}
  local col_numeric = {}
  for c = 1, num_cols do
    local mw = math.max(min_w, vim.fn.strdisplaywidth(tostring(eff_headers[c] or "")))
    col_numeric[c] = infer_numeric(eff_rows, c)
    for r = 1, #eff_rows do
      local dw = vim.fn.strdisplaywidth(eff_rows[r][c] or "")
      if dw > mw then
        mw = dw
      end
    end
    if max_w and mw > max_w then
      mw = max_w
    end
    col_widths[c] = mw
  end

  local function render_row(cells, is_hdr)
    local parts = {}
    if style.outer_vsep then
      parts[#parts + 1] = style.vsep
    end
    for c = 1, num_cols do
      local val = tostring(cells[c] or "")
      if style.is_markdown then
        val = val:gsub("|", "\\|")
      end
      local formatted = pad_cell(val, col_widths[c], not is_hdr and col_numeric[c], max_w)
      parts[#parts + 1] = " " .. formatted .. " "
      if c < num_cols or style.outer_vsep then
        parts[#parts + 1] = style.vsep
      end
    end
    return table.concat(parts)
  end

  local lines = {}
  if style.top then
    lines[#lines + 1] = border_line(style.top, col_widths, style.outer_vsep)
  end
  lines[#lines + 1] = render_row(eff_headers, true)

  if style.is_markdown then
    local sep = { "|" }
    for c = 1, num_cols do
      local d = math.max(1, col_widths[c] - 1)
      if col_numeric[c] then
        sep[#sep + 1] = " " .. string.rep("-", d) .. ": |"
      else
        sep[#sep + 1] = " :" .. string.rep("-", d) .. " |"
      end
    end
    lines[#lines + 1] = table.concat(sep)
  elseif style.is_simple then
    local sep = {}
    for c = 1, num_cols do
      sep[#sep + 1] = string.rep("-", col_widths[c])
    end
    lines[#lines + 1] = table.concat(sep, style.vsep)
  elseif style.header_sep then
    lines[#lines + 1] = border_line(style.header_sep, col_widths, style.outer_vsep)
  end

  local row_sep = style.row_sep and border_line(style.row_sep, col_widths, style.outer_vsep) or nil
  for r = 1, #eff_rows do
    lines[#lines + 1] = render_row(eff_rows[r], false)
    if row_sep and r < #eff_rows then
      lines[#lines + 1] = row_sep
    end
  end

  if style.bot then
    lines[#lines + 1] = border_line(style.bot, col_widths, style.outer_vsep)
  end

  if opts.fence then
    local lang = type(opts.fence) == "string" and opts.fence or (style.is_markdown and "markdown" or "")
    table.insert(lines, 1, "```" .. lang)
    lines[#lines + 1] = "```"
  end

  return opts.as_lines and lines or table.concat(lines, "\n")
end

--- Generate formatted text table from an active Table View state (`st.columns` + `st.page_rows`)
function M.from_table_state(st, opts)
  opts = opts or {}
  local headers = {}
  local cols = {}
  for _, c in ipairs(st.columns or {}) do
    if not (st.hidden_cols and st.hidden_cols[c.name]) then
      headers[#headers + 1] = c.name
      cols[#cols + 1] = c
    end
  end
  local rows = {}
  for _, row in ipairs(st.page_rows or {}) do
    local arr = {}
    for idx, c in ipairs(cols) do
      arr[idx] = row[c.name]
    end
    rows[#rows + 1] = arr
  end
  return M.generate_table(headers, rows, opts)
end

--- Generate formatted text table directly from raw CSV/TSV or JSON/JSONL buffer lines
function M.from_buffer(bufnr, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local text = table.concat(lines, "\n")
  local trimmed = vim.trim(text)
  local ft = vim.bo[bufnr].filetype or ""
  local name = (vim.api.nvim_buf_get_name(bufnr) or ""):lower()

  local is_json = ft == "json" or ft == "jsonc" or ft == "jsonl" or ft == "ndjson"
    or name:match("%.json[lc]?$") or name:match("%.ndjson$")
    or trimmed:sub(1, 1) == "{" or trimmed:sub(1, 1) == "["

  if is_json then
    local lua_backend = require("super_datatables.engine.lua_backend")
    local headers, obj_rows, err = lua_backend.parse_json_text(text)
    if not headers then
      return nil, err
    end
    local arr_rows = {}
    for _, r in ipairs(obj_rows) do
      local arr = {}
      for c, h in ipairs(headers) do
        arr[c] = r[h]
      end
      arr_rows[#arr_rows + 1] = arr
    end
    return M.generate_table(headers, arr_rows, opts)
  end

  local parsed = csv_parser.parse_lines(lines)
  local arr_rows = {}
  for _, r in ipairs(parsed.rows) do
    local arr = {}
    for c, h in ipairs(parsed.headers) do
      arr[c] = r[h]
    end
    arr_rows[#arr_rows + 1] = arr
  end
  return M.generate_table(parsed.headers, arr_rows, opts)
end

return M
