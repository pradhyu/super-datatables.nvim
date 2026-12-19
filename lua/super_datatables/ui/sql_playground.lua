-- Pure-Lua 2-pane floating Live DuckDB SQL Analytics Playground with rainbow & zebra ASCII output.

local config = require("super_datatables.config")
local highlights = require("super_datatables.highlights")
local duckdb = require("super_datatables.engine.duckdb")
local sources = require("super_datatables.engine.sources")
local help_ui = require("super_datatables.ui.help")

local M = {}

local NS_SQL_TBL = vim.api.nvim_create_namespace("super_datatables_sql_table")
local history = { "SELECT * FROM flat_data LIMIT 50" }
local history_idx = 1

local state = {
  session = nil,
  owns_session = false,
  prompt_buf = nil,
  prompt_win = nil,
  out_buf = nil,
  out_win = nil,
  mode = "table", -- "table" | "json"
  last_rows = nil,
  last_sql = "",
  last_output = "",
  timer = nil,
  on_promote = nil,
}

local function close_playground()
  if state.timer then
    state.timer:stop()
    state.timer:close()
    state.timer = nil
  end
  if state.prompt_win and vim.api.nvim_win_is_valid(state.prompt_win) then
    pcall(vim.api.nvim_win_close, state.prompt_win, true)
  end
  if state.out_win and vim.api.nvim_win_is_valid(state.out_win) then
    pcall(vim.api.nvim_win_close, state.out_win, true)
  end
  if state.owns_session and state.session then
    pcall(function() state.session:close() end)
  end
  state.prompt_win = nil
  state.out_win = nil
  state.prompt_buf = nil
  state.out_buf = nil
  state.session = nil
  state.owns_session = false
end

local function format_ascii_table(rows)
  if not rows or #rows == 0 then
    return "(0 rows)", nil
  end
  highlights.ensure_synced()

  local col_names = {}
  local seen = {}
  for k in pairs(rows[1]) do
    if k ~= "_dt_rowid" and not seen[k] then
      seen[k] = true
      col_names[#col_names + 1] = k
    end
  end
  table.sort(col_names)

  local widths = {}
  for _, c in ipairs(col_names) do
    widths[c] = math.min(32, math.max(3, vim.fn.strdisplaywidth(c)))
  end
  local max_rows = math.min(#rows, 200)
  for r = 1, max_rows do
    for _, c in ipairs(col_names) do
      local v = rows[r][c]
      local s = (v == nil or v == vim.NIL) and "NULL" or tostring(v):gsub("[\r\n]+", " ")
      widths[c] = math.min(32, math.max(widths[c], vim.fn.strdisplaywidth(s)))
    end
  end

  local function pad(s, w)
    local dw = vim.fn.strdisplaywidth(s)
    if dw > w then
      return s:sub(1, math.max(1, w - 1)) .. "…"
    end
    return s .. string.rep(" ", w - dw)
  end

  local sep_parts, hdr_parts = {}, {}
  for _, c in ipairs(col_names) do
    sep_parts[#sep_parts + 1] = string.rep("─", widths[c])
    hdr_parts[#hdr_parts + 1] = " " .. pad(c, widths[c]) .. " "
  end

  local rainbow_cols = config.options.rainbow_columns ~= false
  local zebra_rows = config.options.zebra_rows ~= false
  local zebra_cols = config.options.zebra_columns ~= false
  local palette_len = math.max(1, highlights.num_rainbow or 10)

  local lines = {
    "┌─" .. table.concat(sep_parts, "─┬─") .. "─┐",
    "│" .. table.concat(hdr_parts, "│") .. "│",
    "├─" .. table.concat(sep_parts, "─┼─") .. "─┤",
  }
  local hls = {
    { 0, 0, #lines[1], "SuperDtBorder", 20 },
    { 1, 0, #lines[2], "SuperDtHeader", 20 },
    { 2, 0, #lines[3], "SuperDtBorder", 20 },
  }
  if rainbow_cols then
    local bpos = #"│"
    for cidx, cell_str in ipairs(hdr_parts) do
      local slot = ((cidx - 1) % palette_len) + 1
      hls[#hls + 1] = { 1, bpos, bpos + #cell_str, "SuperDtHeaderRainbow" .. slot, 40 }
      bpos = bpos + #cell_str + #"│"
    end
  end

  for r = 1, max_rows do
    local parts, is_null = {}, {}
    for cidx, c in ipairs(col_names) do
      local v = rows[r][c]
      local nil_v = (v == nil or v == vim.NIL)
      is_null[cidx] = nil_v
      local s = nil_v and "NULL" or tostring(v):gsub("[\r\n]+", " ")
      parts[#parts + 1] = " " .. pad(s, widths[c]) .. " "
    end
    local line_idx = #lines
    local line_str = "│" .. table.concat(parts, "│") .. "│"
    lines[#lines + 1] = line_str

    local is_alt = zebra_rows and (r % 2 == 0)
    if is_alt then
      hls[#hls + 1] = { line_idx, 0, #line_str, "SuperDtRowAlt", 30 }
    end

    local bpos = #"│"
    for cidx, cell_str in ipairs(parts) do
      if zebra_cols and (cidx % 2 == 1) then
        hls[#hls + 1] = { line_idx, bpos, bpos + #cell_str, is_alt and "SuperDtRowAltColOdd" or "SuperDtColOdd", 40 }
      end
      if is_null[cidx] then
        hls[#hls + 1] = { line_idx, bpos, bpos + #cell_str, "SuperDtNull", 80 }
      elseif rainbow_cols then
        local slot = ((cidx - 1) % palette_len) + 1
        hls[#hls + 1] = { line_idx, bpos, bpos + #cell_str, "SuperDtRainbow" .. slot, 80 }
      end
      bpos = bpos + #cell_str + #"│"
    end
  end

  local bot_idx = #lines
  lines[#lines + 1] = "└─" .. table.concat(sep_parts, "─┴─") .. "─┘"
  hls[#hls + 1] = { bot_idx, 0, #lines[#lines], "SuperDtBorder", 20 }
  if #rows > max_rows then
    lines[#lines + 1] = string.format("... (%d more rows — press <C-o> to open in 2D Table View)", #rows - max_rows)
  end
  return table.concat(lines, "\n"), hls
end

local function render_output(rows, err, elapsed_ms)
  if not state.out_buf or not vim.api.nvim_buf_is_valid(state.out_buf) then
    return
  end
  local text, hls
  local ft = "text"
  if err then
    text = "DuckDB SQL Error:\n\n" .. err
  else
    state.last_rows = rows or {}
    if state.mode == "json" then
      text = vim.json.encode(state.last_rows)
      ft = "json"
    else
      text, hls = format_ascii_table(state.last_rows)
    end
    state.last_output = text
  end

  vim.bo[state.out_buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.out_buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
  vim.bo[state.out_buf].modifiable = false
  vim.bo[state.out_buf].filetype = ft

  vim.api.nvim_buf_clear_namespace(state.out_buf, NS_SQL_TBL, 0, -1)
  if hls then
    for _, h in ipairs(hls) do
      pcall(vim.api.nvim_buf_set_extmark, state.out_buf, NS_SQL_TBL, h[1], h[2], {
        end_col = h[3],
        hl_group = h[4],
        priority = h[5] or 50,
      })
    end
  end

  if state.out_win and vim.api.nvim_win_is_valid(state.out_win) then
    local badge = err and " ⚠ Error "
      or string.format(" ✓ %d rows in %.1f ms [%s] ", #(rows or {}), elapsed_ms or 0, state.mode:upper())
    pcall(vim.api.nvim_win_set_config, state.out_win, {
      title = " Output —" .. badge .. "│ <C-t>/<C-j> view │ <C-o> table │ <C-y> yank │ <C-w> export │ ? help │ q close ",
      title_pos = "center",
    })
  end
end

local function run_now()
  if not state.prompt_buf or not vim.api.nvim_buf_is_valid(state.prompt_buf) or not state.session then
    return
  end
  local sql = vim.trim(table.concat(vim.api.nvim_buf_get_lines(state.prompt_buf, 0, -1, false), "\n"))
  if sql == "" then return end
  state.last_sql = sql
  state.session:query(sql, function(res)
    render_output(res.rows, res.error, res.elapsed_ms)
  end)
end

local function schedule_run()
  if not state.timer then
    state.timer = vim.uv.new_timer()
  end
  state.timer:stop()
  local delay = (config.options.table and config.options.table.sql_debounce_ms) or 180
  state.timer:start(delay, 0, vim.schedule_wrap(run_now))
end

local function open_windows(initial_sql, col_hint)
  local total_w = math.min(130, math.floor(vim.o.columns * 0.90))
  local total_h = math.min(36, math.floor(vim.o.lines * 0.85))
  local prompt_h = 5
  local out_h = math.max(10, total_h - prompt_h - 3)
  local start_row = math.floor((vim.o.lines - (prompt_h + out_h + 3)) / 2)
  local start_col = math.floor((vim.o.columns - total_w) / 2)

  state.prompt_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[state.prompt_buf].buftype = "nofile"
  vim.bo[state.prompt_buf].bufhidden = "wipe"
  vim.bo[state.prompt_buf].filetype = "sql"
  vim.api.nvim_buf_set_lines(state.prompt_buf, 0, -1, false, vim.split(initial_sql or history[#history], "\n", { plain = true }))

  local hint = col_hint and (" │ cols: " .. col_hint:sub(1, 44)) or ""
  state.prompt_win = vim.api.nvim_open_win(state.prompt_buf, true, {
    relative = "editor",
    width = total_w,
    height = prompt_h,
    row = start_row,
    col = start_col,
    style = "minimal",
    border = "rounded",
    title = " 󰆼 DuckDB SQL (tables: flat_data, raw_data)" .. hint .. " │ <CR> run │ ? help ",
    title_pos = "center",
  })

  state.out_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[state.out_buf].buftype = "nofile"
  vim.bo[state.out_buf].bufhidden = "wipe"
  vim.bo[state.out_buf].modifiable = false

  state.out_win = vim.api.nvim_open_win(state.out_buf, false, {
    relative = "editor",
    width = total_w,
    height = out_h,
    row = start_row + prompt_h + 2,
    col = start_col,
    style = "minimal",
    border = "rounded",
    title = " Output — running... ",
    title_pos = "center",
  })
  vim.wo[state.out_win].wrap = false

  local grp = vim.api.nvim_create_augroup("SuperDtSqlPlayground", { clear = true })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = grp,
    buffer = state.prompt_buf,
    callback = schedule_run,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = grp,
    buffer = state.prompt_buf,
    once = true,
    callback = close_playground,
  })

  local function bind_common(buf)
    vim.keymap.set("n", "q", close_playground, { buffer = buf, silent = true })
    vim.keymap.set("n", "<Esc>", close_playground, { buffer = buf, silent = true })
    vim.keymap.set("n", "?", function() help_ui.open("sql") end, { buffer = buf, silent = true })
    vim.keymap.set({ "n", "i" }, "<F1>", function()
      vim.cmd("stopinsert")
      help_ui.open("sql")
    end, { buffer = buf, silent = true })
    vim.keymap.set("n", "<Tab>", function()
      local cur = vim.api.nvim_get_current_win()
      if cur == state.prompt_win and state.out_win and vim.api.nvim_win_is_valid(state.out_win) then
        vim.api.nvim_set_current_win(state.out_win)
      elseif state.prompt_win and vim.api.nvim_win_is_valid(state.prompt_win) then
        vim.api.nvim_set_current_win(state.prompt_win)
      end
    end, { buffer = buf, silent = true })
    vim.keymap.set({ "n", "i" }, "<C-t>", function()
      state.mode = "table"
      render_output(state.last_rows, nil, 0)
    end, { buffer = buf, silent = true })
    vim.keymap.set({ "n", "i" }, "<C-j>", function()
      state.mode = "json"
      render_output(state.last_rows, nil, 0)
    end, { buffer = buf, silent = true })
    vim.keymap.set({ "n", "i" }, "<C-y>", function()
      if state.last_output and state.last_output ~= "" then
        vim.fn.setreg("+", state.last_output)
        vim.fn.setreg('"', state.last_output)
        vim.notify("super-datatables: Copied SQL output to clipboard.", vim.log.levels.INFO)
      end
    end, { buffer = buf, silent = true })
    vim.keymap.set({ "n", "i" }, "<C-o>", function()
      local sql = state.last_sql
      local sess = state.session
      local promote = state.on_promote
      state.owns_session = false
      close_playground()
      if promote and sess and sql ~= "" then
        promote(sess, sql)
      elseif sess and sql ~= "" then
        require("super_datatables.ui.table_view").open_custom_sql(sess, "SQL Result", sql)
      end
    end, { buffer = buf, silent = true })
    vim.keymap.set({ "n", "i" }, "<C-w>", function()
      local sql = (state.last_sql or ""):gsub(";%s*$", "")
      local sess = state.session
      if not sess or sql == "" then return end
      vim.ui.input({ prompt = "Export SQL result (.csv / .parquet / .json): ", default = vim.fn.tempname() .. ".csv", completion = "file" }, function(path)
        if not path or vim.trim(path) == "" then return end
        local out = vim.fn.expand(vim.trim(path))
        local fmt = out:lower():match("%.parquet$") and "(FORMAT PARQUET)"
          or (out:lower():match("%.json$") and "(FORMAT JSON, ARRAY true)")
          or "(FORMAT CSV, HEADER true)"
        sess:query(string.format("COPY (%s) TO %s %s", sql, duckdb.sql_str(out), fmt), function(res)
          if res.error then
            vim.notify("super-datatables: Export failed: " .. res.error, vim.log.levels.ERROR)
          else
            vim.notify("super-datatables: Exported SQL result to " .. out, vim.log.levels.INFO)
          end
        end)
      end)
    end, { buffer = buf, silent = true })
  end

  bind_common(state.prompt_buf)
  bind_common(state.out_buf)

  vim.keymap.set("n", "<CR>", function()
    local q = vim.trim(table.concat(vim.api.nvim_buf_get_lines(state.prompt_buf, 0, -1, false), "\n"))
    if q ~= "" and history[#history] ~= q then
      history[#history + 1] = q
      history_idx = #history
    end
    run_now()
  end, { buffer = state.prompt_buf, silent = true })

  vim.keymap.set("i", "<C-p>", function()
    if #history > 0 then
      history_idx = math.max(1, history_idx - 1)
      vim.api.nvim_buf_set_lines(state.prompt_buf, 0, -1, false, vim.split(history[history_idx], "\n", { plain = true }))
      schedule_run()
    end
  end, { buffer = state.prompt_buf, silent = true })

  vim.keymap.set("i", "<C-n>", function()
    if #history > 0 then
      history_idx = math.min(#history, history_idx + 1)
      vim.api.nvim_buf_set_lines(state.prompt_buf, 0, -1, false, vim.split(history[history_idx], "\n", { plain = true }))
      schedule_run()
    end
  end, { buffer = state.prompt_buf, silent = true })

  run_now()
end

function M.open_with_session(session, opts)
  opts = opts or {}
  close_playground()
  state.session = session
  state.owns_session = opts.owns_session == true
  state.mode = "table"
  state.on_promote = opts.on_promote
  open_windows(opts.initial_sql or "SELECT * FROM flat_data LIMIT 50", opts.col_hint)
end

function M.open_for_buffer(bufnr, initial_sql)
  if not duckdb.ensure_available() then
    return false
  end
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  sources.load_buffer(bufnr, function(backend, meta, err)
    if err or not backend or backend.kind ~= "duckdb" then
      vim.notify("super-datatables: SQL Playground requires DuckDB (" .. tostring(err or "unavailable") .. ")", vim.log.levels.ERROR)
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
      local names = {}
      for _, c in ipairs(vinfo.columns) do names[#names + 1] = c.name end
      M.open_with_session(backend.session, {
        owns_session = true,
        initial_sql = initial_sql,
        col_hint = table.concat(names, ", "),
      })
    end)
  end)
  return true
end

return M
