-- Pure-Lua floating analytics & preview modals for super-datatables.nvim:
--   1. Excel-style Column AutoFilter (distinct values checklist + custom expressions)
--   2. Value Frequency Histogram (<CR> filters table)
--   3. SUMMARIZE Dataset Profile
--   4. Vertical Record / Nested Cell Inspector Card
--   5. Interactive Multi-Style Table Exporter Preview (Markdown/ASCII/Unicode/Rounded/Grid/Simple)

local views = require("super_datatables.engine.views")
local exporter = require("super_datatables.engine.exporter")
local help_ui = require("super_datatables.ui.help")

local M = {}

local function open_float(lines, opts)
  opts = opts or {}
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  if opts.filetype then
    vim.bo[buf].filetype = opts.filetype
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local w = math.min(opts.width or 86, math.floor(vim.o.columns * 0.88))
  local h = math.min(opts.height or math.max(8, #lines + 1), math.floor(vim.o.lines * 0.82))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = w,
    height = h,
    row = math.floor((vim.o.lines - h) / 2),
    col = math.floor((vim.o.columns - w) / 2),
    style = "minimal",
    border = "rounded",
    title = opts.title or " SuperDatatables ",
    title_pos = "center",
  })
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = opts.wrap == true

  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  vim.keymap.set("n", "q", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "?", function()
    help_ui.open(opts.help_topic or "autofilter")
  end, { buffer = buf, silent = true })
  return buf, win, close
end

local function fmt_val(v, max_len)
  if v == nil or v == vim.NIL then
    return "<NULL>"
  end
  local s = tostring(v):gsub("[\r\n]+", " ")
  if max_len and #s > max_len then
    return s:sub(1, max_len - 1) .. "…"
  end
  return s
end

local function pad_right(s, w)
  local dw = vim.fn.strdisplaywidth(s)
  return dw >= w and s or (s .. string.rep(" ", w - dw))
end

local function pad_left(s, w)
  local dw = vim.fn.strdisplaywidth(s)
  return dw >= w and s or (string.rep(" ", w - dw) .. s)
end

--- 1. Excel-style Column AutoFilter popup
function M.open_autofilter(backend, col_meta, state, on_apply)
  backend:value_frequencies(col_meta, state, 100, function(rows, err)
    if err then
      vim.notify("super-datatables: AutoFilter error: " .. tostring(err), vim.log.levels.ERROR)
      return
    end
    local total = 0
    for _, r in ipairs(rows) do
      total = total + (tonumber(r.cnt) or 0)
    end

    local selected = {}
    local existing = state.filters and state.filters[col_meta.name]
    if existing and existing.op == "in" and type(existing.values) == "table" then
      for _, v in ipairs(existing.values) do
        selected[tostring(v)] = true
      end
    end

    local items = {}
    for _, r in ipairs(rows) do
      local key = (r.val == nil or r.val == vim.NIL) and "__NULL__" or tostring(r.val)
      items[#items + 1] = { key = key, label = fmt_val(r.val, 40), cnt = tonumber(r.cnt) or 0 }
    end

    local header_lines = 3
    local function build_lines()
      local out = {
        "  <Space> toggle │ <CR> apply │ e expression (>100, ~regex, null) │ a all │ c clear │ ? help │ q quit",
        "  " .. string.rep("─", 80),
        string.format("  %-4s %-42s %10s %8s", "Sel", "Value", "Count", "%"),
      }
      for _, it in ipairs(items) do
        local mark = selected[it.key] and "[x]" or "[ ]"
        local pct = total > 0 and (it.cnt * 100.0 / total) or 0
        out[#out + 1] = string.format("  %s  %-42s %10d %7.1f%%", mark, it.label, it.cnt, pct)
      end
      return out
    end

    local buf, win, close = open_float(build_lines(), {
      width = 88,
      height = math.min(28, #items + 5),
      title = string.format(" 󰈲 AutoFilter: %s (%s) ", col_meta.name, col_meta.badge),
    })

    local function redraw()
      if not vim.api.nvim_buf_is_valid(buf) then return end
      local cur = vim.api.nvim_win_get_cursor(win)
      vim.bo[buf].modifiable = true
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, build_lines())
      vim.bo[buf].modifiable = false
      pcall(vim.api.nvim_win_set_cursor, win, cur)
    end

    pcall(vim.api.nvim_win_set_cursor, win, { math.min(header_lines + 1, #items + header_lines), 0 })

    vim.keymap.set("n", "<Space>", function()
      local it = items[vim.api.nvim_win_get_cursor(win)[1] - header_lines]
      if it then
        selected[it.key] = not selected[it.key]
        redraw()
      end
    end, { buffer = buf, silent = true })

    vim.keymap.set("n", "a", function()
      for _, it in ipairs(items) do selected[it.key] = true end
      redraw()
    end, { buffer = buf, silent = true })

    vim.keymap.set("n", "c", function()
      selected = {}
      redraw()
    end, { buffer = buf, silent = true })

    vim.keymap.set("n", "e", function()
      close()
      vim.ui.input({ prompt = string.format("Filter '%s' (e.g. >100, !=foo, ~^CL, null, text): ", col_meta.name) }, function(input)
        if input ~= nil then
          on_apply(views.parse_filter_expr(input))
        end
      end)
    end, { buffer = buf, silent = true })

    vim.keymap.set("n", "<CR>", function()
      local vals = {}
      for _, it in ipairs(items) do
        if selected[it.key] then vals[#vals + 1] = it.key end
      end
      if #vals == 0 then
        local it = items[vim.api.nvim_win_get_cursor(win)[1] - header_lines]
        if it then vals = { it.key } end
      end
      close()
      on_apply(#vals > 0 and { op = "in", values = vals } or nil)
    end, { buffer = buf, silent = true })
  end)
end

--- 2. Value Frequency Histogram (<CR> filters table to highlighted bucket)
function M.open_frequency(backend, col_meta, state, on_pick_value)
  backend:value_frequencies(col_meta, state, 100, function(rows, err)
    if err then
      vim.notify("super-datatables: Frequency query error: " .. tostring(err), vim.log.levels.ERROR)
      return
    end
    local total, max_cnt = 0, 1
    for _, r in ipairs(rows) do
      local c = tonumber(r.cnt) or 0
      total = total + c
      if c > max_cnt then max_cnt = c end
    end

    local header_lines = 3
    local lines = {
      string.format("  Column: %s [%s] │ Distinct shown: %d │ Total rows: %d │ <CR> filter │ y yank │ q quit", col_meta.name, col_meta.badge, #rows, total),
      "  " .. string.rep("─", 88),
      "  " .. pad_right("Value", 32) .. " │ " .. pad_left("Count", 9) .. " │ " .. pad_left("%", 7) .. " │ Distribution",
    }
    local keys = {}
    for _, r in ipairs(rows) do
      local cnt = tonumber(r.cnt) or 0
      local pct = total > 0 and (cnt * 100.0 / total) or 0
      local bar_w = math.max(1, math.floor((cnt / max_cnt) * 26 + 0.5))
      local key = (r.val == nil or r.val == vim.NIL) and "__NULL__" or tostring(r.val)
      keys[#keys + 1] = key
      lines[#lines + 1] = "  "
        .. pad_right(fmt_val(r.val, 32), 32)
        .. " │ "
        .. pad_left(tostring(cnt), 9)
        .. " │ "
        .. pad_left(string.format("%.1f%%", pct), 7)
        .. " │ "
        .. string.rep("█", bar_w)
    end

    local buf, win, close = open_float(lines, {
      width = 96,
      height = math.min(30, #lines + 2),
      title = string.format(" 📊 Value Frequencies: %s ", col_meta.name),
    })

    vim.keymap.set("n", "<CR>", function()
      local key = keys[vim.api.nvim_win_get_cursor(win)[1] - header_lines]
      if key and on_pick_value then
        close()
        on_pick_value(key == "__NULL__" and { op = "is_null" } or { op = "=", value = key })
      end
    end, { buffer = buf, silent = true })

    vim.keymap.set("n", "y", function()
      local txt = table.concat(lines, "\n")
      vim.fn.setreg("+", txt)
      vim.fn.setreg('"', txt)
      vim.notify("super-datatables: Copied frequency histogram to clipboard.", vim.log.levels.INFO)
    end, { buffer = buf, silent = true })
  end)
end

--- 3. Dataset SUMMARIZE Statistical Profile
function M.open_profile(backend, state)
  backend:summarize(state, function(rows, err, elapsed_ms)
    if err then
      vim.notify("super-datatables: SUMMARIZE failed: " .. tostring(err), vim.log.levels.ERROR)
      return
    end
    local cols = {
      { key = "column_name", title = "Column", w = 22 },
      { key = "column_type", title = "Type", w = 14 },
      { key = "count", title = "Count", w = 8, right = true },
      { key = "approx_unique", title = "Distinct", w = 9, right = true },
      { key = "null_percentage", title = "Null%", w = 7, right = true },
      { key = "min", title = "Min", w = 12, right = true },
      { key = "q50", title = "Median", w = 10, right = true },
      { key = "avg", title = "Mean", w = 10, right = true },
      { key = "max", title = "Max", w = 12, right = true },
    }
    local hdr_parts, sep_parts = {}, {}
    for _, c in ipairs(cols) do
      hdr_parts[#hdr_parts + 1] = c.right and pad_left(c.title, c.w) or pad_right(c.title, c.w)
      sep_parts[#sep_parts + 1] = string.rep("─", c.w)
    end
    local lines = {
      string.format("  Dataset SUMMARIZE Profile (%d columns, %.1f ms) │ y yank │ q close", #rows, elapsed_ms or 0),
      "  " .. table.concat(sep_parts, "─┼─"),
      "  " .. table.concat(hdr_parts, " │ "),
      "  " .. table.concat(sep_parts, "─┼─"),
    }
    for _, r in ipairs(rows) do
      local parts = {}
      for _, c in ipairs(cols) do
        local v = r[c.key]
        local s
        if v == nil or v == vim.NIL then
          s = "—"
        elseif (c.key == "avg" or c.key == "q50") and tonumber(v) then
          s = string.format("%.2f", tonumber(v))
        else
          s = fmt_val(v, c.w)
        end
        parts[#parts + 1] = c.right and pad_left(s, c.w) or pad_right(s, c.w)
      end
      lines[#lines + 1] = "  " .. table.concat(parts, " │ ")
    end

    local buf = open_float(lines, {
      width = 132,
      height = math.min(32, #lines + 2),
      title = " 📊 Dataset SUMMARIZE Profile ",
    })
    vim.keymap.set("n", "y", function()
      local txt = table.concat(lines, "\n")
      vim.fn.setreg("+", txt)
      vim.fn.setreg('"', txt)
      vim.notify("super-datatables: Copied SUMMARIZE profile to clipboard.", vim.log.levels.INFO)
    end, { buffer = buf, silent = true })
  end)
end

--- 4. Vertical Record / Nested Cell Inspector Card
function M.open_record_card(row_obj, columns, active_col)
  if not row_obj then
    vim.notify("super-datatables: No row under cursor.", vim.log.levels.WARN)
    return
  end
  local pretty = vim.json.encode(row_obj)
  if active_col and active_col.is_nested and row_obj[active_col.name] ~= nil then
    local raw = tostring(row_obj[active_col.name])
    local ok, dec = pcall(vim.json.decode, raw)
    if ok then
      pretty = vim.inspect(dec)
    end
  else
    local lines = {}
    for _, c in ipairs(columns or {}) do
      local v = row_obj[c.name]
      local s = (v == nil or v == vim.NIL) and "NULL" or tostring(v)
      lines[#lines + 1] = string.format("  %-24s [%4s] : %s", c.name, c.badge or "STR", s)
    end
    local buf = open_float(lines, {
      width = 96,
      height = math.min(34, #lines + 2),
      title = " 󰈙 Record Inspector (y copy JSON │ q close) ",
      wrap = true,
    })
    vim.keymap.set("n", "y", function()
      vim.fn.setreg("+", pretty)
      vim.fn.setreg('"', pretty)
      vim.notify("super-datatables: Copied record JSON to clipboard.", vim.log.levels.INFO)
    end, { buffer = buf, silent = true })
    return
  end

  local lines = vim.split(pretty, "\n", { plain = true })
  local buf = open_float(lines, {
    width = 92,
    height = math.min(32, #lines + 2),
    filetype = "lua",
    title = string.format(" 󰈙 Nested Cell: %s (y copy │ q close) ", active_col.name),
    wrap = true,
  })
  vim.keymap.set("n", "y", function()
    vim.fn.setreg("+", pretty)
    vim.fn.setreg('"', pretty)
    vim.notify("super-datatables: Copied nested value to clipboard.", vim.log.levels.INFO)
  end, { buffer = buf, silent = true })
end

--- 5. Interactive Multi-Style Table Export Preview Float (Markdown/ASCII/Unicode/Rounded/Grid/Simple)
function M.open_table_preview(source_fn, initial_style)
  local style_idx = 1
  for i, s in ipairs(exporter.STYLE_ORDER) do
    if s == (initial_style or "markdown") then
      style_idx = i
      break
    end
  end
  local fenced = false

  local buf, win = open_float({ "Rendering..." }, {
    width = 110,
    height = 28,
    filetype = "markdown",
    title = " 🔤 Table Export Preview ",
    help_topic = "table",
  })

  local function current_text()
    local style = exporter.STYLE_ORDER[style_idx]
    local text, err = source_fn({ style = style, fence = fenced })
    return text or ("Error: " .. tostring(err)), style
  end

  local function render()
    if not vim.api.nvim_buf_is_valid(buf) then return end
    local text, style = current_text()
    local lines = vim.split(text, "\n", { plain = true })
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    vim.bo[buf].filetype = (style == "markdown" or fenced) and "markdown" or "text"
    if vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_set_config, win, {
        title = string.format(
          " 🔤 Table Preview [%s%s] │ m/a/u/r/g/s style │ <Tab> cycle │ f fence │ y yank │ w save │ q close ",
          style:upper(),
          fenced and " +fence" or ""
        ),
        title_pos = "center",
      })
    end
  end

  render()

  local style_keys = { m = 1, a = 2, u = 3, r = 4, g = 5, s = 6 }
  for k, idx in pairs(style_keys) do
    vim.keymap.set("n", k, function()
      style_idx = idx
      render()
    end, { buffer = buf, silent = true })
  end
  vim.keymap.set("n", "<Tab>", function()
    style_idx = (style_idx % #exporter.STYLE_ORDER) + 1
    render()
  end, { buffer = buf, silent = true })
  vim.keymap.set("n", "<S-Tab>", function()
    style_idx = ((style_idx - 2) % #exporter.STYLE_ORDER) + 1
    render()
  end, { buffer = buf, silent = true })
  vim.keymap.set("n", "f", function()
    fenced = not fenced
    render()
  end, { buffer = buf, silent = true })
  vim.keymap.set("n", "y", function()
    local text, style = current_text()
    vim.fn.setreg("+", text)
    vim.fn.setreg('"', text)
    vim.notify("super-datatables: Copied " .. style:upper() .. " table to clipboard.", vim.log.levels.INFO)
  end, { buffer = buf, silent = true })
  vim.keymap.set("n", "w", function()
    local text, style = current_text()
    local ext = (style == "markdown") and ".md" or ".txt"
    vim.ui.input({ prompt = "Save formatted table to: ", default = vim.fn.getcwd() .. "/table" .. ext, completion = "file" }, function(path)
      if path and vim.trim(path) ~= "" then
        local out = vim.fn.expand(vim.trim(path))
        vim.fn.writefile(vim.split(text, "\n", { plain = true }), out)
        vim.notify("super-datatables: Saved table to " .. out, vim.log.levels.INFO)
      end
    end)
  end, { buffer = buf, silent = true })

  return buf, win
end

return M
