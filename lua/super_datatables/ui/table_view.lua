-- Unified 2D virtualized DataTable viewport for super-datatables.nvim.
-- Works seamlessly across CSV, TSV, DSV, JSON, JSONL/NDJSON, Parquet, .gz, and multi-file folders/globs
-- on top of DuckDB (primary) or the zero-dependency pure-Lua fallback backend.

local config = require("super_datatables.config")
local highlights = require("super_datatables.highlights")
local duckdb = require("super_datatables.engine.duckdb")
local sources = require("super_datatables.engine.sources")
local views = require("super_datatables.engine.views")
local exporter = require("super_datatables.engine.exporter")
local modals = require("super_datatables.ui.modals")
local sql_ui = require("super_datatables.ui.sql_playground")
local help_ui = require("super_datatables.ui.help")

local M = {}

local NS = vim.api.nvim_create_namespace("super_datatables_table_view")
local active_sessions = {} -- view_buf -> state

local BORDERS = {
  unicode = { tl = "┌", tm = "┬", tr = "┐", ml = "├", mm = "┼", mr = "┤", bl = "└", bm = "┴", br = "┘", h = "─", v = "│" },
  ascii   = { tl = "+", tm = "+", tr = "+", ml = "+", mm = "+", mr = "+", bl = "+", bm = "+", br = "+", h = "-", v = "|" },
  rounded = { tl = "╭", tm = "┬", tr = "╮", ml = "├", mm = "┼", mr = "┤", bl = "╰", bm = "┴", br = "╯", h = "─", v = "│" },
  heavy   = { tl = "┏", tm = "┳", tr = "┓", ml = "┣", mm = "╋", mr = "┫", bl = "┗", bm = "┻", br = "┛", h = "━", v = "┃" },
}
local BORDER_ORDER = { "unicode", "ascii", "rounded", "heavy" }

local function format_cell(val, col_meta)
  if val == nil or val == vim.NIL then
    return "NULL", "SuperDtNull"
  end
  if col_meta.is_nested then
    local raw = tostring(val)
    local ok, dec = pcall(vim.json.decode, raw)
    if ok and type(dec) == "table" then
      if col_meta.badge == "LIST" then
        return string.format("[%d items]", #dec), "SuperDtNested"
      else
        local n = 0
        for _ in pairs(dec) do n = n + 1 end
        return string.format("{%d keys}", n), "SuperDtNested"
      end
    end
    return raw:gsub("[\r\n]+", " "), "SuperDtNested"
  end
  if col_meta.badge == "BOOL" then
    return tostring(val), "SuperDtBool"
  end
  if col_meta.is_numeric then
    return tostring(val), "SuperDtNum"
  end
  return tostring(val):gsub("[\r\n]+", " "), nil
end

local function truncate_display(str, max_w)
  if vim.fn.strdisplaywidth(str) <= max_w then
    return str
  end
  if max_w <= 1 then
    return "…"
  end
  local out = ""
  local n = vim.fn.strchars(str)
  for i = 0, n - 1 do
    local ch = vim.fn.strcharpart(str, i, 1)
    if vim.fn.strdisplaywidth(out .. ch) > max_w - 1 then
      break
    end
    out = out .. ch
  end
  return out .. "…"
end

local function pad_cell(str, width, align_right)
  local txt = truncate_display(str, width)
  local pad = math.max(0, width - vim.fn.strdisplaywidth(txt))
  if align_right then
    return string.rep(" ", pad) .. txt
  end
  return txt .. string.rep(" ", pad)
end

local function compute_widths(st)
  local tbl_cfg = config.options.table or {}
  local min_w = tbl_cfg.min_col_width or 8
  local max_w = tbl_cfg.max_col_width or 36
  st.col_widths = {}
  for idx, c in ipairs(st.columns) do
    local w = vim.fn.strdisplaywidth(c.name) + #(c.badge or "STR") + 4
    for _, row in ipairs(st.page_rows or {}) do
      local txt = format_cell(row[c.name], c)
      local dw = vim.fn.strdisplaywidth(txt)
      if dw > w then w = dw end
    end
    st.col_widths[idx] = math.max(min_w, math.min(max_w, w))
  end
end

local function visible_columns(st)
  local pinned, scroll = {}, {}
  for idx, c in ipairs(st.columns) do
    if not st.hidden_cols[c.name] then
      if st.pinned_cols[c.name] then
        pinned[#pinned + 1] = idx
      else
        scroll[#scroll + 1] = idx
      end
    end
  end

  local out = {}
  for _, idx in ipairs(pinned) do out[#out + 1] = idx end

  local win_w = (st.view_win and vim.api.nvim_win_is_valid(st.view_win)) and vim.api.nvim_win_get_width(st.view_win) or 120
  local used = 8
  for _, idx in ipairs(pinned) do
    used = used + (st.col_widths[idx] or 14) + 3
  end

  local left = math.max(1, st.left_col or 1)
  local cur_scroll_pos = nil
  for pos, idx in ipairs(scroll) do
    if idx == st.cur_col then
      cur_scroll_pos = pos
      break
    end
  end
  if cur_scroll_pos and cur_scroll_pos < left then
    left = cur_scroll_pos
    st.left_col = left
  end

  local picked = {}
  for pos = left, #scroll do
    local idx = scroll[pos]
    local w = (st.col_widths[idx] or 14) + 3
    if #picked > 0 and used + w > win_w - 2 then
      break
    end
    picked[#picked + 1] = idx
    used = used + w
  end

  if cur_scroll_pos and #picked > 0 then
    local last_picked_pos = left + #picked - 1
    if cur_scroll_pos > last_picked_pos then
      st.left_col = cur_scroll_pos
      return visible_columns(st)
    end
  end

  for _, idx in ipairs(picked) do out[#out + 1] = idx end
  return out
end

local function compute_heatmap_bounds(st, vis)
  if not st.heatmap then
    return nil
  end
  local bounds = {}
  for _, cidx in ipairs(vis) do
    local c = st.columns[cidx]
    if c and c.is_numeric then
      local lo, hi = nil, nil
      for _, row in ipairs(st.page_rows or {}) do
        local n = tonumber(row[c.name])
        if n then
          if not lo or n < lo then lo = n end
          if not hi or n > hi then hi = n end
        end
      end
      if lo and hi and hi > lo then
        bounds[cidx] = { lo = lo, hi = hi }
      end
    end
  end
  return bounds
end

local function format_footer(st)
  local col = st.columns[st.cur_col]
  if not col then
    return " 󰆼 Ready "
  end
  local cs = st.footer_stats
  if not cs then
    return string.format(" 📊 Col: %s [%s] │ loading stats...", col.name, col.badge)
  end
  local total = tonumber(cs.total) or 0
  local non_null = tonumber(cs.non_null) or 0
  local nulls = math.max(0, total - non_null)
  local distinct = tonumber(cs.distinct_cnt) or 0
  if col.is_numeric and cs.sum_val ~= nil and cs.sum_val ~= vim.NIL then
    return string.format(
      " 📊 %s [%s] │ COUNT: %d │ DISTINCT: %d │ NULL: %d │ SUM: %.2f │ AVG: %.2f │ MED: %.2f │ MIN: %s │ MAX: %s",
      col.name, col.badge, total, distinct, nulls,
      tonumber(cs.sum_val) or 0, tonumber(cs.avg_val) or 0, tonumber(cs.med_val) or 0,
      tostring(cs.min_val), tostring(cs.max_val)
    )
  end
  return string.format(
    " 📊 %s [%s] │ COUNT: %d │ NON-NULL: %d │ NULL: %d │ DISTINCT: %d │ <f> filter │ <gv> freq │ <gs> SUMMARIZE │ <gq> SQL",
    col.name, col.badge, total, non_null, nulls, distinct
  )
end

local function render_grid(st)
  if not st.view_buf or not vim.api.nvim_buf_is_valid(st.view_buf) then
    return
  end
  highlights.ensure_synced()
  compute_widths(st)

  local vis = visible_columns(st)
  st.vis_cols = vis
  local heat_bounds = compute_heatmap_bounds(st, vis)

  local b = BORDERS[st.border_style] or BORDERS.unicode
  local palette_len = math.max(1, highlights.num_rainbow or 10)

  local filter_cnt = 0
  for _ in pairs(st.filters) do filter_cnt = filter_cnt + 1 end

  local root_badge = st.root_array and ("$." .. st.root_array) or (st.format and st.format:upper() or "DATA")
  if #st.view_stack > 0 then
    root_badge = root_badge .. " › " .. st.view_stack[#st.view_stack].label
  end

  local dirty_n = st.backend and st.backend.dirty_count and st.backend:dirty_count() or 0
  local engine_tag = (st.backend and st.backend.kind == "duckdb") and "DuckDB" or "Lua"

  local tags_bar = {}
  if filter_cnt > 0 then tags_bar[#tags_bar + 1] = string.format("󰈲 %d Filter%s", filter_cnt, filter_cnt == 1 and "" or "s") end
  if st.grep and st.grep ~= "" then tags_bar[#tags_bar + 1] = ' "' .. st.grep .. '"' end
  if dirty_n > 0 then tags_bar[#tags_bar + 1] = string.format("● %d edited (w save)", dirty_n) end
  if st.rainbow_columns then tags_bar[#tags_bar + 1] = "🌈" end
  if st.heatmap then tags_bar[#tags_bar + 1] = "🔥" end

  local banner = string.format(
    " 󰓫 %s │ %s (%s) │ Rows: %d / %d │ Cols: %d%s │ %.1fms ",
    engine_tag,
    st.label,
    root_badge,
    st.filtered_rows or 0,
    st.total_rows or 0,
    #st.columns,
    #tags_bar > 0 and (" │ " .. table.concat(tags_bar, " │ ")) or "",
    st.last_ms or 0
  )

  local row_w = 5
  local top_seg = { string.rep(b.h, row_w + 2) }
  local mid_seg = { string.rep(b.h, row_w + 2) }
  local bot_seg = { string.rep(b.h, row_w + 2) }
  local hdr_cells = { " " .. pad_cell("#", row_w, true) .. " " }
  local hdr_spans = {}

  for pos, cidx in ipairs(vis) do
    local c = st.columns[cidx]
    local w = st.col_widths[cidx]
    top_seg[#top_seg + 1] = string.rep(b.h, w + 2)
    mid_seg[#mid_seg + 1] = string.rep(b.h, w + 2)
    bot_seg[#bot_seg + 1] = string.rep(b.h, w + 2)

    local tags = {}
    if st.pinned_cols[c.name] then tags[#tags + 1] = "🔒" end
    if st.filters[c.name] then tags[#tags + 1] = "󰈲" end
    if st.sort_col == c.name then tags[#tags + 1] = (st.sort_dir == "DESC") and "▼" or "▲" end
    local suffix = #tags > 0 and (" " .. table.concat(tags, "")) or (" [" .. c.badge .. "]")
    local cell_txt = " " .. pad_cell(c.name .. suffix, w, false) .. " "
    hdr_cells[#hdr_cells + 1] = cell_txt
    hdr_spans[#hdr_spans + 1] = { pos = pos, cidx = cidx, col = c }
  end

  local lines = {
    banner,
    b.tl .. table.concat(top_seg, b.tm) .. b.tr,
    b.v .. table.concat(hdr_cells, b.v) .. b.v,
    b.ml .. table.concat(mid_seg, b.mm) .. b.mr,
  }

  local hls = {
    { 0, 0, #lines[1], "SuperDtBanner", 20 },
    { 1, 0, #lines[2], "SuperDtBorder", 20 },
    { 2, 0, #lines[3], "SuperDtHeader", 20 },
    { 3, 0, #lines[4], "SuperDtBorder", 20 },
  }

  -- Header cell highlights & 1-indexed display click spans
  st.col_click_spans = {}
  do
    local vlen = #b.v
    local byte_pos = vlen + #hdr_cells[1] + vlen
    local disp_col = 1 + vim.fn.strdisplaywidth(b.v .. hdr_cells[1] .. b.v)
    for i, hs in ipairs(hdr_spans) do
      local cell_str = hdr_cells[i + 1]
      local len = #cell_str
      local disp_w = vim.fn.strdisplaywidth(cell_str)
      st.col_click_spans[#st.col_click_spans + 1] = {
        cidx = hs.cidx,
        col = hs.col,
        start_col = disp_col,
        end_col = disp_col + disp_w - 1,
      }
      if hs.cidx == st.cur_col then
        hls[#hls + 1] = { 2, byte_pos, byte_pos + len, "SuperDtHeaderActive", 70 }
      elseif st.filters[hs.col.name] then
        hls[#hls + 1] = { 2, byte_pos, byte_pos + len, "SuperDtHeaderFiltered", 60 }
      elseif st.rainbow_columns then
        local slot = ((hs.cidx - 1) % palette_len) + 1
        hls[#hls + 1] = { 2, byte_pos, byte_pos + len, "SuperDtHeaderRainbow" .. slot, 40 }
      elseif st.pinned_cols[hs.col.name] then
        hls[#hls + 1] = { 2, byte_pos, byte_pos + len, "SuperDtHeaderPinned", 40 }
      end
      byte_pos = byte_pos + len + vlen
      disp_col = disp_col + disp_w + 1
    end
  end

  local rows = st.page_rows or {}
  if #rows == 0 then
    lines[#lines + 1] = b.v .. "  (No matching rows — press F or <C-f> to clear filters)"
  else
    local vlen = #b.v
    for r_idx, row in ipairs(rows) do
      local abs_row = (st.top_row - 1) + r_idx
      local is_cur_row = (abs_row == st.cur_row)
      local is_alt_row = st.zebra_rows and (abs_row % 2 == 0)
      local row_cells = { " " .. pad_cell(tostring(abs_row), row_w, true) .. " " }
      local cell_meta = {}
      for pos, cidx in ipairs(vis) do
        local c = st.columns[cidx]
        local w = st.col_widths[cidx]
        local raw_v = row[c.name]
        local txt, type_hl = format_cell(raw_v, c)
        local padded = " " .. pad_cell(txt, w, c.is_numeric) .. " "
        row_cells[#row_cells + 1] = padded
        local is_dirty = st.backend and st.backend.is_dirty and row._rowid and st.backend:is_dirty(row._rowid, c.name) or false
        cell_meta[pos] = { cidx = cidx, col = c, len = #padded, type_hl = type_hl, raw = raw_v, dirty = is_dirty }
      end

      local line_idx = #lines
      local line_str = b.v .. table.concat(row_cells, b.v) .. b.v
      lines[#lines + 1] = line_str

      if is_cur_row then
        hls[#hls + 1] = { line_idx, 0, #line_str, "SuperDtCursorRow", 50 }
      elseif is_alt_row then
        hls[#hls + 1] = { line_idx, 0, #line_str, "SuperDtRowAlt", 30 }
      end

      local bpos = vlen + #row_cells[1] + vlen
      for pos, cm in ipairs(cell_meta) do
        if is_cur_row and cm.cidx == st.cur_col then
          hls[#hls + 1] = { line_idx, bpos, bpos + cm.len, "SuperDtCursorCell", 110 }
        else
          if cm.dirty then
            hls[#hls + 1] = { line_idx, bpos, bpos + cm.len, "SuperDtCellModified", 95 }
          else
            if st.zebra_columns and (pos % 2 == 1) and not is_cur_row then
              hls[#hls + 1] = { line_idx, bpos, bpos + cm.len, is_alt_row and "SuperDtRowAltColOdd" or "SuperDtColOdd", 40 }
            end
            local heat_applied = false
            if heat_bounds and heat_bounds[cm.cidx] and not is_cur_row then
              local n = tonumber(cm.raw)
              if n then
                local bd = heat_bounds[cm.cidx]
                local ratio = (n - bd.lo) / (bd.hi - bd.lo)
                local hgrp = ratio < 0.33 and "SuperDtHeatLow" or (ratio < 0.67 and "SuperDtHeatMid" or "SuperDtHeatHigh")
                hls[#hls + 1] = { line_idx, bpos, bpos + cm.len, hgrp, 85 }
                heat_applied = true
              end
            end
            if not heat_applied then
              if st.rainbow_columns then
                if cm.type_hl == "SuperDtNull" then
                  hls[#hls + 1] = { line_idx, bpos, bpos + cm.len, "SuperDtNull", 80 }
                else
                  local slot = ((cm.cidx - 1) % palette_len) + 1
                  hls[#hls + 1] = { line_idx, bpos, bpos + cm.len, "SuperDtRainbow" .. slot, 80 }
                end
              elseif cm.type_hl then
                hls[#hls + 1] = { line_idx, bpos, bpos + cm.len, cm.type_hl, 80 }
              end
            end
          end
        end
        bpos = bpos + cm.len + vlen
      end
    end
  end

  lines[#lines + 1] = b.bl .. table.concat(bot_seg, b.bm) .. b.br
  hls[#hls + 1] = { #lines - 1, 0, #lines[#lines], "SuperDtBorder", 20 }

  if not (config.options.table and config.options.table.show_footer_stats == false) then
    lines[#lines + 1] = format_footer(st)
    hls[#hls + 1] = { #lines - 1, 0, #lines[#lines], "SuperDtFooter", 20 }
  end

  local edit_hint = (st.backend and st.backend.editable) and " │ e edit │ w save" or ""
  lines[#lines + 1] = " Keys: hjkl nav │ f filter │ / grep │ s/S sort │ gr rainbow │ gz rows │ gm heat │ gB border"
    .. edit_hint
    .. " │ gt preview │ gv freq │ gs profile │ gq SQL │ X export │ ? help │ q quit"
  hls[#hls + 1] = { #lines - 1, 0, #lines[#lines], "SuperDtKeyHint", 20 }

  vim.bo[st.view_buf].modifiable = true
  vim.api.nvim_buf_set_lines(st.view_buf, 0, -1, false, lines)
  vim.bo[st.view_buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(st.view_buf, NS, 0, -1)
  for _, h in ipairs(hls) do
    pcall(vim.api.nvim_buf_set_extmark, st.view_buf, NS, h[1], h[2], {
      end_col = h[3],
      hl_group = h[4],
      priority = h[5] or 50,
    })
  end
end

local function refresh_footer(st)
  local col = st.columns[st.cur_col]
  if not col or not st.backend then return end
  st.backend:column_stats(col, st, function(stats)
    if st.columns[st.cur_col] and st.columns[st.cur_col].name == col.name then
      st.footer_stats = stats
      render_grid(st)
    end
  end)
end

local function sync_sql_bar(st)
  if not st.sql_buf or not vim.api.nvim_buf_is_valid(st.sql_buf) then return end
  if st.sql_win and vim.api.nvim_win_is_valid(st.sql_win) and vim.api.nvim_get_current_win() == st.sql_win then
    return
  end
  local sql_text = st.active_inline_sql or views.current_query_sql(st)
  vim.api.nvim_buf_set_lines(st.sql_buf, 0, -1, false, vim.split(sql_text, "\n", { plain = true }))
end

local function close_sql_bar(st)
  if st.sql_win and vim.api.nvim_win_is_valid(st.sql_win) then
    pcall(vim.api.nvim_win_close, st.sql_win, true)
  end
  st.sql_win = nil
  st.sql_buf = nil
end

local function fetch_page(st, also_footer)
  if not st.backend then return end
  st.backend:query_page(st, function(page, err)
    if err then
      vim.notify("super-datatables: Query error: " .. tostring(err), vim.log.levels.ERROR)
      return
    end
    st.page_rows = page.rows or {}
    st.filtered_rows = page.filtered_rows or 0
    st.last_ms = page.elapsed_ms or 0
    if st.cur_row > math.max(1, st.filtered_rows) then
      st.cur_row = math.max(1, st.filtered_rows)
    end
    render_grid(st)
    sync_sql_bar(st)
    if also_footer then
      refresh_footer(st)
    end
  end)
end

local function rebuild_and_fetch(st, opts)
  if not st.backend then return end
  st.backend:build_views(opts, function(vinfo, err)
    if err then
      vim.notify("super-datatables: View build failed: " .. tostring(err), vim.log.levels.ERROR)
      return
    end
    st.columns = vinfo.columns
    st.total_rows = vinfo.total_rows
    st.flatten_depth = vinfo.flatten_depth
    st.cur_col = math.max(1, math.min(st.cur_col or 1, #st.columns))
    st.cur_row = 1
    st.top_row = 1
    st.left_col = 1
    st.footer_stats = nil
    fetch_page(st, true)
  end)
end

local function toggle_sql_bar(st)
  if st.backend.kind ~= "duckdb" then
    vim.notify("super-datatables: SQL bar requires DuckDB CLI (install `duckdb` on $PATH).", vim.log.levels.WARN)
    return
  end
  if st.sql_win and vim.api.nvim_win_is_valid(st.sql_win) then
    close_sql_bar(st)
    if st.view_win and vim.api.nvim_win_is_valid(st.view_win) then
      vim.api.nvim_set_current_win(st.view_win)
    end
    return
  end
  if not st.view_win or not vim.api.nvim_win_is_valid(st.view_win) then return end

  vim.api.nvim_set_current_win(st.view_win)
  vim.cmd("aboveleft 4split")
  local sql_win = vim.api.nvim_get_current_win()
  local sql_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[sql_buf].buftype = "nofile"
  vim.bo[sql_buf].bufhidden = "wipe"
  vim.bo[sql_buf].filetype = "sql"
  vim.api.nvim_win_set_buf(sql_win, sql_buf)
  vim.wo[sql_win].number = false
  vim.wo[sql_win].relativenumber = false
  vim.wo[sql_win].signcolumn = "no"
  vim.wo[sql_win].wrap = true
  vim.wo[sql_win].winfixheight = true
  vim.wo[sql_win].winbar = "%#SuperDtBanner# 󰆼 DuckDB SQL │ <CR>/<C-s> run │ <C-r> reset │ <Tab> table │ ? help │ q hide %*"

  st.sql_win = sql_win
  st.sql_buf = sql_buf
  vim.api.nvim_buf_set_lines(sql_buf, 0, -1, false, vim.split(st.active_inline_sql or views.current_query_sql(st), "\n", { plain = true }))

  local function run_inline_sql()
    if not vim.api.nvim_buf_is_valid(sql_buf) then return end
    local raw = vim.trim(table.concat(vim.api.nvim_buf_get_lines(sql_buf, 0, -1, false), "\n"))
    if raw == "" then return end
    st.active_inline_sql = raw
    st.backend:apply_inline_sql(raw, st.columns, function(res, err)
      if err then
        vim.notify("super-datatables SQL error: " .. tostring(err), vim.log.levels.ERROR)
        return
      end
      st.columns = res.columns
      st.total_rows = res.total_rows
      st.filters = {}
      st.grep = nil
      st.sort_col = nil
      st.cur_col = math.max(1, math.min(st.cur_col or 1, #st.columns))
      st.cur_row = 1
      st.top_row = 1
      st.left_col = 1
      st.footer_stats = nil
      fetch_page(st, true)
    end)
  end

  local function reset_sql()
    st.active_inline_sql = nil
    st.filters = {}
    st.grep = nil
    st.sort_col = nil
    rebuild_and_fetch(st, {
      root_array = st.root_array,
      has_filename = st.has_filename,
      flatten_depth = st.flatten_depth,
      custom_sql = st.custom_sql,
    })
  end

  vim.keymap.set("n", "<CR>", run_inline_sql, { buffer = sql_buf, silent = true })
  vim.keymap.set({ "n", "i" }, "<C-s>", function()
    vim.cmd("stopinsert")
    run_inline_sql()
  end, { buffer = sql_buf, silent = true })
  vim.keymap.set({ "n", "i" }, "<C-r>", function()
    vim.cmd("stopinsert")
    reset_sql()
  end, { buffer = sql_buf, silent = true })
  vim.keymap.set("n", "<Tab>", function()
    if st.view_win and vim.api.nvim_win_is_valid(st.view_win) then
      vim.api.nvim_set_current_win(st.view_win)
    end
  end, { buffer = sql_buf, silent = true })
  vim.keymap.set("n", "?", function() help_ui.open("sql") end, { buffer = sql_buf, silent = true })
  vim.keymap.set("n", "q", function() toggle_sql_bar(st) end, { buffer = sql_buf, silent = true })
  vim.keymap.set("n", "gq", function() toggle_sql_bar(st) end, { buffer = sql_buf, silent = true })
end

local function current_row_obj(st)
  local rel = (st.cur_row - st.top_row) + 1
  return st.page_rows and st.page_rows[rel] or nil
end

local function attach_keymaps(st)
  local buf = st.view_buf
  local function map(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, desc = desc })
  end

  local function move_row(delta)
    if (st.filtered_rows or 0) == 0 then return end
    local target = math.max(1, math.min(st.filtered_rows, st.cur_row + delta))
    st.cur_row = target
    local bot = st.top_row + st.page_size - 1
    if target < st.top_row then
      st.top_row = target
      fetch_page(st, false)
    elseif target > bot then
      st.top_row = math.max(1, target - st.page_size + 1)
      fetch_page(st, false)
    else
      render_grid(st)
    end
  end

  local function move_col(delta)
    if #st.columns == 0 then return end
    local cur = st.cur_col
    for _ = 1, #st.columns do
      cur = cur + delta
      if cur < 1 then cur = 1 break end
      if cur > #st.columns then cur = #st.columns break end
      if not st.hidden_cols[st.columns[cur].name] then break end
    end
    if cur ~= st.cur_col then
      st.cur_col = cur
      st.footer_stats = nil
      render_grid(st)
      refresh_footer(st)
    end
  end

  -- Navigation
  map("j", function() move_row(1) end, "Next row")
  map("<Down>", function() move_row(1) end, "Next row")
  map("k", function() move_row(-1) end, "Previous row")
  map("<Up>", function() move_row(-1) end, "Previous row")
  map("l", function() move_col(1) end, "Next column")
  map("<Right>", function() move_col(1) end, "Next column")
  map("<Tab>", function() move_col(1) end, "Next column")
  map("h", function() move_col(-1) end, "Previous column")
  map("<Left>", function() move_col(-1) end, "Previous column")
  map("<S-Tab>", function() move_col(-1) end, "Previous column")
  map("<C-d>", function() move_row(math.max(1, math.floor(st.page_size / 2))) end, "Half-page down")
  map("<C-u>", function() move_row(-math.max(1, math.floor(st.page_size / 2))) end, "Half-page up")
  map("gg", function()
    st.cur_row = 1
    st.top_row = 1
    fetch_page(st, false)
  end, "First row")
  map("G", function()
    local last = math.max(1, st.filtered_rows or 1)
    st.cur_row = last
    st.top_row = math.max(1, last - st.page_size + 1)
    fetch_page(st, false)
  end, "Last row")
  map("0", function()
    st.cur_col = 1
    st.left_col = 1
    st.footer_stats = nil
    render_grid(st)
    refresh_footer(st)
  end, "First column")
  map("$", function()
    st.cur_col = math.max(1, #st.columns)
    st.footer_stats = nil
    render_grid(st)
    refresh_footer(st)
  end, "Last column")

  -- Visual toggles (Rainbow, Zebra Rows, Heatmap, Borders)
  map("gr", function() M.toggle_rainbow_columns(buf) end, "Toggle rainbow column colors")
  map("gz", function() M.toggle_zebra_rows(buf) end, "Toggle alternating row backgrounds")
  map("gm", function() M.toggle_heatmap(buf) end, "Toggle numeric heatmap")
  map("gB", function() M.cycle_border_style(buf) end, "Cycle table border style")
  map("gA", function()
    st.border_style = (st.border_style == "ascii") and "unicode" or "ascii"
    render_grid(st)
    vim.notify("super-datatables: Border style -> " .. st.border_style, vim.log.levels.INFO)
  end, "Toggle ASCII / Unicode borders")

  -- Filtering & Sorting
  map("f", function()
    local col = st.columns[st.cur_col]
    if not col then return end
    modals.open_autofilter(st.backend, col, st, function(flt)
      st.filters[col.name] = flt
      st.cur_row = 1
      st.top_row = 1
      fetch_page(st, true)
    end)
  end, "Open Excel-style AutoFilter")

  map("fv", function()
    local col = st.columns[st.cur_col]
    local row = current_row_obj(st)
    if not col or not row then return end
    local v = row[col.name]
    st.filters[col.name] = (v == nil or v == vim.NIL) and { op = "is_null" } or { op = "=", value = tostring(v) }
    st.cur_row = 1
    st.top_row = 1
    fetch_page(st, true)
  end, "Filter column == active cell")

  map("fx", function()
    local col = st.columns[st.cur_col]
    local row = current_row_obj(st)
    if not col or not row then return end
    local v = row[col.name]
    st.filters[col.name] = (v == nil or v == vim.NIL) and { op = "not_null" } or { op = "!=", value = tostring(v) }
    st.cur_row = 1
    st.top_row = 1
    fetch_page(st, true)
  end, "Exclude active cell (!=)")

  map("F", function()
    local col = st.columns[st.cur_col]
    if col and st.filters[col.name] then
      st.filters[col.name] = nil
      st.cur_row = 1
      st.top_row = 1
      fetch_page(st, true)
    end
  end, "Clear filter on current column")

  map("<C-f>", function()
    st.filters = {}
    st.grep = nil
    st.cur_row = 1
    st.top_row = 1
    fetch_page(st, true)
  end, "Clear all filters & search")

  map("/", function()
    vim.ui.input({ prompt = "Global search across all columns: ", default = st.grep or "" }, function(input)
      if input ~= nil then
        st.grep = (vim.trim(input) ~= "") and vim.trim(input) or nil
        st.cur_row = 1
        st.top_row = 1
        fetch_page(st, true)
      end
    end)
  end, "Global search")

  map("s", function()
    local col = st.columns[st.cur_col]
    if col then
      st.sort_col = col.name
      st.sort_dir = "ASC"
      st.top_row = 1
      st.cur_row = 1
      fetch_page(st, false)
    end
  end, "Sort ascending")

  map("S", function()
    local col = st.columns[st.cur_col]
    if col then
      st.sort_col = col.name
      st.sort_dir = "DESC"
      st.top_row = 1
      st.cur_row = 1
      fetch_page(st, false)
    end
  end, "Sort descending")

  -- Column layout
  map("gp", function()
    local col = st.columns[st.cur_col]
    if col then
      st.pinned_cols[col.name] = not st.pinned_cols[col.name] or nil
      render_grid(st)
    end
  end, "Pin / freeze column")

  map("gh", function()
    local col = st.columns[st.cur_col]
    if col then
      st.hidden_cols[col.name] = true
      move_col(1)
      render_grid(st)
    end
  end, "Hide column")

  map("gH", function()
    st.hidden_cols = {}
    render_grid(st)
  end, "Unhide all columns")

  map("gc", function()
    local items = {}
    for idx, c in ipairs(st.columns) do
      items[#items + 1] = { idx = idx, label = string.format("#%d  %s  [%s]", idx, c.name, c.badge) }
    end
    vim.ui.select(items, { prompt = "Jump to Column", format_item = function(it) return it.label end }, function(choice)
      if choice then
        st.hidden_cols[st.columns[choice.idx].name] = nil
        st.cur_col = choice.idx
        st.footer_stats = nil
        render_grid(st)
        refresh_footer(st)
      end
    end)
  end, "Fuzzy jump to column")

  -- Copy-on-Write Cell Editing (CSV/TSV)
  map("e", function()
    local col = st.columns[st.cur_col]
    local row = current_row_obj(st)
    if not col or not row then return end
    if not (st.backend and st.backend.editable and row._rowid) then
      vim.notify("super-datatables: Inline cell editing is supported on single CSV/TSV files (use 'gq' or 'X' for JSON/Parquet).", vim.log.levels.INFO)
      return
    end
    local prev_val = (row[col.name] == nil or row[col.name] == vim.NIL) and "" or tostring(row[col.name])
    vim.ui.input({ prompt = string.format("Edit [%s] (row %d): ", col.name, st.cur_row), default = prev_val }, function(input)
      if input == nil or input == prev_val then return end
      st.backend:update_cell(row._rowid, col.name, input, col, function(ok, err)
        if not ok then
          vim.notify("super-datatables: Edit failed: " .. tostring(err), vim.log.levels.ERROR)
          return
        end
        st.backend.undo_stack[#st.backend.undo_stack + 1] = {
          rowid = row._rowid, col_name = col.name, col_meta = col, old_val = prev_val, new_val = input,
        }
        st.backend.redo_stack = {}
        fetch_page(st, true)
      end)
    end)
  end, "Edit active cell (Copy-on-Write)")

  map("u", function()
    if not (st.backend and st.backend.undo_stack and #st.backend.undo_stack > 0) then
      vim.notify("super-datatables: Nothing to undo.", vim.log.levels.INFO)
      return
    end
    local entry = table.remove(st.backend.undo_stack)
    st.backend:update_cell(entry.rowid, entry.col_name, entry.old_val, entry.col_meta, function(ok)
      if ok then
        st.backend.redo_stack[#st.backend.redo_stack + 1] = entry
        fetch_page(st, true)
      end
    end)
  end, "Undo cell edit")

  map("<C-r>", function()
    if not (st.backend and st.backend.redo_stack and #st.backend.redo_stack > 0) then
      vim.notify("super-datatables: Nothing to redo.", vim.log.levels.INFO)
      return
    end
    local entry = table.remove(st.backend.redo_stack)
    st.backend:update_cell(entry.rowid, entry.col_name, entry.new_val, entry.col_meta, function(ok)
      if ok then
        st.backend.undo_stack[#st.backend.undo_stack + 1] = entry
        fetch_page(st, true)
      end
    end)
  end, "Redo cell edit")

  map("w", function()
    M.save_edits(buf)
  end, "Atomically save CoW cell edits to disk")

  -- JSON Nesting & Drill-Down (DuckDB)
  local function do_unnest()
    local col = st.columns[st.cur_col]
    if not col or col.badge ~= "LIST" or st.backend.kind ~= "duckdb" then
      vim.notify("super-datatables: UNNEST requires DuckDB on a [LIST] array column.", vim.log.levels.INFO)
      return
    end
    local snapshot_tbl = string.format("stack_lvl_%d", #st.view_stack + 1)
    st.backend.session:query("CREATE OR REPLACE TEMP TABLE " .. snapshot_tbl .. " AS SELECT * FROM flat_data", function(r)
      if r.error then
        vim.notify("super-datatables: UNNEST failed: " .. r.error, vim.log.levels.ERROR)
        return
      end
      st.view_stack[#st.view_stack + 1] = {
        label = "UNNEST(" .. col.name .. ")",
        prev_custom_sql = st.custom_sql,
        prev_filters = vim.deepcopy(st.filters),
        prev_root = st.root_array,
      }
      local id = duckdb.sql_ident(col.name)
      local is_struct_list = tostring(col.dtype):match("^STRUCT%(.+%)%[%]$") ~= nil
      local unnest_sql = is_struct_list
        and string.format("SELECT _item.* FROM (SELECT unnest(%s) AS _item FROM %s)", id, snapshot_tbl)
        or string.format("SELECT * EXCLUDE (%s), unnest(%s) AS %s FROM %s", id, id, duckdb.sql_ident(col.name .. "_item"), snapshot_tbl)
      st.custom_sql = unnest_sql
      st.filters = {}
      rebuild_and_fetch(st, { custom_sql = unnest_sql, flatten_depth = st.flatten_depth })
    end)
  end

  map("U", do_unnest, "UNNEST array column into rows")
  map("<CR>", function()
    local col = st.columns[st.cur_col]
    local row = current_row_obj(st)
    if col and col.badge == "LIST" and st.backend.kind == "duckdb" then
      do_unnest()
    elseif row then
      modals.open_record_card(row, st.columns, col)
    end
  end, "UNNEST [LIST] or open Record Card")

  map("<BS>", function()
    if #st.view_stack == 0 then return end
    local prev = table.remove(st.view_stack)
    st.custom_sql = prev.prev_custom_sql
    st.filters = prev.prev_filters or {}
    st.root_array = prev.prev_root
    rebuild_and_fetch(st, {
      root_array = st.root_array,
      has_filename = st.has_filename,
      flatten_depth = st.flatten_depth,
      custom_sql = st.custom_sql,
    })
  end, "Pop drill-down / UNNEST view")

  map("d", function()
    st.flatten_depth = math.min(6, (st.flatten_depth or 2) + 1)
    rebuild_and_fetch(st, { root_array = st.root_array, has_filename = st.has_filename, flatten_depth = st.flatten_depth, custom_sql = st.custom_sql })
  end, "Increase STRUCT flatten depth")

  map("D", function()
    st.flatten_depth = math.max(0, (st.flatten_depth or 2) - 1)
    rebuild_and_fetch(st, { root_array = st.root_array, has_filename = st.has_filename, flatten_depth = st.flatten_depth, custom_sql = st.custom_sql })
  end, "Decrease STRUCT flatten depth")

  map("K", function()
    modals.open_record_card(current_row_obj(st), st.columns, st.columns[st.cur_col])
  end, "Inspect row / nested cell")

  map("R", function()
    local roots = { { label = "$ (raw root table)", name = nil } }
    for _, ar in ipairs(st.array_roots or {}) do
      roots[#roots + 1] = { label = "$." .. ar.name .. " (UNNEST array)", name = ar.name }
    end
    vim.ui.select(roots, { prompt = "Select Table Root", format_item = function(it) return it.label end }, function(choice)
      if choice then
        st.view_stack = {}
        st.custom_sql = nil
        st.filters = {}
        st.root_array = choice.name
        rebuild_and_fetch(st, { root_array = st.root_array, has_filename = st.has_filename, flatten_depth = st.flatten_depth })
      end
    end)
  end, "Switch JSON root array")

  -- Analytics & SQL
  map("gv", function()
    local col = st.columns[st.cur_col]
    if col then
      modals.open_frequency(st.backend, col, st, function(flt)
        st.filters[col.name] = flt
        st.cur_row = 1
        st.top_row = 1
        fetch_page(st, true)
      end)
    end
  end, "Value frequency histogram")

  map("gs", function() modals.open_profile(st.backend, st) end, "SUMMARIZE dataset profile")
  map("gq", function() toggle_sql_bar(st) end, "Toggle docked DuckDB SQL bar")
  map("gQ", function()
    if st.backend.kind ~= "duckdb" then
      vim.notify("super-datatables: SQL Playground requires DuckDB CLI.", vim.log.levels.WARN)
      return
    end
    local names = {}
    for _, c in ipairs(st.columns) do names[#names + 1] = c.name end
    sql_ui.open_with_session(st.backend.session, {
      col_hint = table.concat(names, ", "),
      on_promote = function(_, sql)
        st.view_stack[#st.view_stack + 1] = {
          label = "SQL",
          prev_custom_sql = st.custom_sql,
          prev_filters = vim.deepcopy(st.filters),
          prev_root = st.root_array,
        }
        st.custom_sql = sql
        st.filters = {}
        rebuild_and_fetch(st, { custom_sql = sql, flatten_depth = st.flatten_depth })
      end,
    })
  end, "Open floating DuckDB SQL Playground")

  -- Formatted Text Table Export & Preview Float
  local function yank_style(style_name)
    local txt = exporter.from_table_state(st, { style = style_name })
    vim.fn.setreg("+", txt)
    vim.fn.setreg('"', txt)
    vim.notify("super-datatables: Copied visible rows as " .. style_name:upper() .. " table.", vim.log.levels.INFO)
  end
  map("ym", function() yank_style("markdown") end, "Yank visible page as Markdown table")
  map("ya", function() yank_style("ascii") end, "Yank visible page as ASCII table")
  map("yu", function() yank_style("unicode") end, "Yank visible page as Unicode table")
  map("gt", function()
    modals.open_table_preview(function(opts)
      return exporter.from_table_state(st, opts)
    end, "markdown")
  end, "Open interactive Markdown/ASCII/Unicode table preview")

  -- File Export (CSV / Parquet / JSON / JSONL)
  map("X", function()
    vim.ui.select({
      { fmt = "csv", label = "Export CSV (.csv)" },
      { fmt = "parquet", label = "Export Parquet (.parquet)" },
      { fmt = "json", label = "Export JSON Array (.json)" },
      { fmt = "jsonl", label = "Export JSONL / NDJSON (.jsonl)" },
    }, { prompt = "Export Filtered Dataset", format_item = function(it) return it.label end }, function(choice)
      if not choice then return end
      local def = vim.fn.tempname() .. "." .. choice.fmt
      vim.ui.input({ prompt = "Output path: ", default = def, completion = "file" }, function(path)
        if not path or vim.trim(path) == "" then return end
        local out_path = vim.fn.expand(vim.trim(path))
        st.backend:export(choice.fmt, out_path, st, function(ok, err)
          if not ok then
            vim.notify("super-datatables: Export failed: " .. tostring(err), vim.log.levels.ERROR)
          else
            vim.notify("super-datatables: Exported to " .. out_path, vim.log.levels.INFO)
          end
        end)
      end)
    end)
  end, "Export dataset (CSV / Parquet / JSON / JSONL)")

  -- Mouse interactions
  local function col_at_click(screen_col)
    for _, span in ipairs(st.col_click_spans or {}) do
      if screen_col >= span.start_col and screen_col <= span.end_col then
        return span.cidx, span.col
      end
    end
    return nil, nil
  end

  map("<LeftMouse>", function()
    local mp = vim.fn.getmousepos()
    if not mp or mp.winid ~= st.view_win then return end
    if mp.line == 1 then
      toggle_sql_bar(st)
      return
    end
    local cidx, col = col_at_click(mp.wincol)
    if mp.line == 3 and cidx and col then
      st.cur_col = cidx
      st.footer_stats = nil
      render_grid(st)
      refresh_footer(st)
      modals.open_autofilter(st.backend, col, st, function(flt)
        st.filters[col.name] = flt
        st.cur_row = 1
        st.top_row = 1
        fetch_page(st, true)
      end)
      return
    end
    local rel_row = mp.line - 4
    if rel_row >= 1 and rel_row <= #(st.page_rows or {}) then
      st.cur_row = (st.top_row - 1) + rel_row
      if cidx then
        st.cur_col = cidx
        st.footer_stats = nil
      end
      render_grid(st)
      if cidx then refresh_footer(st) end
    end
  end, "Click header to filter, banner for SQL, cell to select")

  map("<RightMouse>", function()
    local mp = vim.fn.getmousepos()
    if not mp or mp.winid ~= st.view_win then return end
    if mp.line == 3 then
      local cidx, col = col_at_click(mp.wincol)
      if cidx and col then
        st.cur_col = cidx
        if st.sort_col == col.name and st.sort_dir == "ASC" then
          st.sort_dir = "DESC"
        else
          st.sort_col = col.name
          st.sort_dir = "ASC"
        end
        st.top_row = 1
        st.cur_row = 1
        fetch_page(st, true)
      end
    end
  end, "Right-click header to toggle sort")

  map("<2-LeftMouse>", function()
    local mp = vim.fn.getmousepos()
    if not mp or mp.winid ~= st.view_win then return end
    local rel_row = mp.line - 4
    if rel_row >= 1 and rel_row <= #(st.page_rows or {}) then
      st.cur_row = (st.top_row - 1) + rel_row
      local cidx, col = col_at_click(mp.wincol)
      if cidx then st.cur_col = cidx end
      render_grid(st)
      if col and col.badge == "LIST" and st.backend.kind == "duckdb" then
        do_unnest()
      else
        modals.open_record_card(current_row_obj(st), st.columns, st.columns[st.cur_col])
      end
    end
  end, "Double-click cell to inspect or UNNEST")

  map("?", function() help_ui.open("table") end, "Show Help & Examples")
  map("q", function() M.close(buf) end, "Close table view")
end

local function create_table_buffer(backend, meta, opts)
  opts = opts or {}
  vim.cmd("tabnew")
  local view_win = vim.api.nvim_get_current_win()
  local view_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[view_buf].buftype = "nofile"
  vim.bo[view_buf].bufhidden = "wipe"
  vim.bo[view_buf].swapfile = false
  vim.bo[view_buf].filetype = "superdatatables-table"
  pcall(vim.api.nvim_buf_set_name, view_buf, "super-datatables://" .. (meta.label or "table"))
  vim.api.nvim_win_set_buf(view_win, view_buf)
  vim.wo[view_win].number = false
  vim.wo[view_win].relativenumber = false
  vim.wo[view_win].signcolumn = "no"
  vim.wo[view_win].wrap = false
  vim.wo[view_win].cursorline = false

  local tbl_cfg = config.options.table or {}
  local st = {
    backend = backend,
    view_buf = view_buf,
    view_win = view_win,
    label = meta.label or "[Table]",
    format = meta.format or "csv",
    orig_path = meta.orig_path,
    root_array = opts.root_array ~= nil and opts.root_array or (meta.info and meta.info.default_root or nil),
    array_roots = meta.info and meta.info.array_roots or {},
    has_filename = meta.info and meta.info.has_filename or false,
    flatten_depth = tbl_cfg.flatten_depth or 2,
    custom_sql = opts.custom_sql,
    view_stack = {},
    columns = {},
    col_widths = {},
    vis_cols = {},
    pinned_cols = {},
    hidden_cols = {},
    filters = {},
    grep = nil,
    sort_col = nil,
    sort_dir = "ASC",
    cur_row = 1,
    cur_col = 1,
    top_row = 1,
    left_col = 1,
    page_size = tbl_cfg.page_size or 30,
    total_rows = 0,
    filtered_rows = 0,
    page_rows = {},
    footer_stats = nil,
    last_ms = meta.elapsed_ms or 0,
    rainbow_columns = config.options.rainbow_columns ~= false,
    zebra_rows = config.options.zebra_rows ~= false,
    zebra_columns = config.options.zebra_columns ~= false,
    heatmap = config.options.heatmap == true,
    border_style = config.options.border_style or "unicode",
  }

  active_sessions[view_buf] = st
  attach_keymaps(st)

  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = view_buf,
    once = true,
    callback = function()
      local s = active_sessions[view_buf]
      if s and s.backend then
        pcall(function() s.backend:close() end)
      end
      active_sessions[view_buf] = nil
    end,
  })

  rebuild_and_fetch(st, {
    root_array = st.root_array,
    has_filename = st.has_filename,
    flatten_depth = st.flatten_depth,
    custom_sql = st.custom_sql,
  })
  return st
end

function M.close(view_buf)
  view_buf = view_buf or vim.api.nvim_get_current_buf()
  local st = active_sessions[view_buf]
  if not st then return end
  active_sessions[view_buf] = nil
  close_sql_bar(st)
  if st.backend then
    pcall(function() st.backend:close() end)
  end
  if st.view_win and vim.api.nvim_win_is_valid(st.view_win) then
    if #vim.api.nvim_tabpage_list_wins(0) > 1 then
      pcall(vim.api.nvim_win_close, st.view_win, true)
    else
      pcall(vim.cmd, "tabclose")
    end
  end
end

function M.open_buffer(bufnr, root_array)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  sources.load_buffer(bufnr, function(backend, meta, err)
    if err or not backend then
      vim.notify("super-datatables: Failed to load buffer: " .. tostring(err), vim.log.levels.ERROR)
      return
    end
    create_table_buffer(backend, meta, { root_array = root_array })
  end)
  return true
end

function M.open_path_or_glob(target, pattern)
  sources.load_path_or_glob(target, {
    pattern = pattern,
    callback = function(backend, meta, err)
      if err or not backend then
        vim.notify("super-datatables: " .. tostring(err), vim.log.levels.ERROR)
        return
      end
      create_table_buffer(backend, meta, {})
    end,
  })
  return true
end

function M.open_custom_sql(session, label, sql)
  local backend = views.new_duckdb_backend(session, { label = label or "SQL Result", format = "sql" })
  return create_table_buffer(backend, { label = label or "SQL Result", format = "sql", info = {} }, { custom_sql = sql })
end

function M.profile_current(bufnr)
  local cur_buf = bufnr or vim.api.nvim_get_current_buf()
  local active = active_sessions[cur_buf]
  if active then
    modals.open_profile(active.backend, active)
    return true
  end
  sources.load_buffer(cur_buf, function(backend, meta, err)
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
      modals.open_profile(backend, { filters = {}, grep = nil, columns = vinfo.columns })
      vim.defer_fn(function() pcall(function() backend:close() end) end, 5000)
    end)
  end)
  return true
end

function M.toggle_rainbow_columns(view_buf)
  local st = active_sessions[view_buf or vim.api.nvim_get_current_buf()]
  if not st then return nil end
  st.rainbow_columns = not st.rainbow_columns
  render_grid(st)
  vim.notify("super-datatables: Rainbow columns " .. (st.rainbow_columns and "ON" or "OFF"), vim.log.levels.INFO)
  return st.rainbow_columns
end

function M.toggle_zebra_rows(view_buf)
  local st = active_sessions[view_buf or vim.api.nvim_get_current_buf()]
  if not st then return nil end
  st.zebra_rows = not st.zebra_rows
  render_grid(st)
  vim.notify("super-datatables: Alternating row shading " .. (st.zebra_rows and "ON" or "OFF"), vim.log.levels.INFO)
  return st.zebra_rows
end

function M.toggle_heatmap(view_buf)
  local st = active_sessions[view_buf or vim.api.nvim_get_current_buf()]
  if not st then return nil end
  st.heatmap = not st.heatmap
  render_grid(st)
  vim.notify("super-datatables: Numeric heatmap " .. (st.heatmap and "ON" or "OFF"), vim.log.levels.INFO)
  return st.heatmap
end

function M.cycle_border_style(view_buf)
  local st = active_sessions[view_buf or vim.api.nvim_get_current_buf()]
  if not st then return nil end
  local cur_i = 1
  for i, name in ipairs(BORDER_ORDER) do
    if name == st.border_style then cur_i = i break end
  end
  st.border_style = BORDER_ORDER[(cur_i % #BORDER_ORDER) + 1]
  render_grid(st)
  vim.notify("super-datatables: Border style -> " .. st.border_style, vim.log.levels.INFO)
  return st.border_style
end

function M.save_edits(view_buf, out_path)
  local st = active_sessions[view_buf or vim.api.nvim_get_current_buf()]
  if not st or not st.backend then return false end
  local target = out_path or st.orig_path
  if not target or target == "" then
    vim.ui.input({ prompt = "Save edited CSV to: ", default = vim.fn.getcwd() .. "/edited.csv", completion = "file" }, function(p)
      if p and vim.trim(p) ~= "" then
        M.save_edits(view_buf, vim.fn.expand(vim.trim(p)))
      end
    end)
    return true
  end
  st.backend:save_edits(target, function(ok, err)
    if not ok then
      vim.notify("super-datatables: Save failed: " .. tostring(err), vim.log.levels.ERROR)
      return
    end
    st.orig_path = target
    render_grid(st)
    vim.notify("super-datatables: Atomically saved edits to " .. target, vim.log.levels.INFO)
  end)
  return true
end

function M.get_active_state(bufnr)
  return active_sessions[bufnr or vim.api.nvim_get_current_buf()]
end

return M
