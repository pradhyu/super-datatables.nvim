-- Unified ephemeral Rainbow & Alternating Row (Zebra) highlights for raw data edit buffers:
--   * CSV / TSV / DSV : RFC 4180 quote-aware rainbow columns + comment styling + alternating row bg
--   * JSON / JSONC    : Nesting-depth rainbow brackets & object keys + alternating row bg
--   * JSONL / NDJSON  : Per-field rainbow columns on compact single-line records + alternating row bg

local config = require("super_datatables.config")
local highlights = require("super_datatables.highlights")
local csv_parser = require("super_datatables.engine.csv_parser")

local M = {}

local NS = vim.api.nvim_create_namespace("super_datatables_editor_hl")
local AUG = vim.api.nvim_create_augroup("SuperDatatablesEditorHl", { clear = true })

local provider_registered = false
local buf_overrides = {} -- bufnr -> { rainbow?: bool, zebra_rows?: bool }
local delim_cache = {} -- bufnr -> { tick, delim }
local depth_cache = {} -- bufnr -> { tick, depths }
local win_state = {}

local MAX_EXACT_DEPTH_LINES = 20000

local function color_slot(idx, palette_len)
  local n = math.max(1, palette_len or 10)
  return ((math.max(1, idx) - 1) % n) + 1
end

--- Classify a raw edit buffer as "csv", "json", or nil
function M.detect_buffer_kind(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end
  local bt = vim.bo[bufnr].buftype
  if bt ~= "" and bt ~= "acwrite" then
    return nil
  end
  local ft = (vim.bo[bufnr].filetype or ""):lower()
  if ft == "csv" or ft == "tsv" or ft == "dsv" then
    return "csv"
  end
  if ft == "json" or ft == "jsonc" or ft == "jsonl" or ft == "ndjson" then
    return "json"
  end
  local name = (vim.api.nvim_buf_get_name(bufnr) or ""):lower()
  if name:match("%.csv$") or name:match("%.tsv$") or name:match("%.dsv$") then
    return "csv"
  end
  if name:match("%.json$") or name:match("%.jsonc$") or name:match("%.jsonl$") or name:match("%.ndjson$") then
    return "json"
  end
  return nil
end

function M.get_state(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local ed = config.options.editor or {}
  local ov = buf_overrides[bufnr] or {}
  local enabled = ed.enabled ~= false
  local rainbow = ov.rainbow
  if rainbow == nil then
    rainbow = enabled and (ed.rainbow ~= false)
  end
  local zebra_rows = ov.zebra_rows
  if zebra_rows == nil then
    zebra_rows = enabled and (ed.zebra_rows ~= false)
  end
  return { rainbow = rainbow, zebra_rows = zebra_rows }
end

local function redraw_buf(bufnr)
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    pcall(vim.cmd, "redraw")
  end
end

function M.set_rainbow(bufnr, val)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  buf_overrides[bufnr] = buf_overrides[bufnr] or {}
  buf_overrides[bufnr].rainbow = val == true
  highlights.ensure_synced()
  redraw_buf(bufnr)
  return buf_overrides[bufnr].rainbow
end

function M.toggle_rainbow(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local next_val = not M.get_state(bufnr).rainbow
  M.set_rainbow(bufnr, next_val)
  vim.notify("super-datatables: Editor rainbow colors " .. (next_val and "ON" or "OFF"), vim.log.levels.INFO)
  return next_val
end

function M.set_zebra_rows(bufnr, val)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  buf_overrides[bufnr] = buf_overrides[bufnr] or {}
  buf_overrides[bufnr].zebra_rows = val == true
  highlights.ensure_synced()
  redraw_buf(bufnr)
  return buf_overrides[bufnr].zebra_rows
end

function M.toggle_zebra_rows(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local next_val = not M.get_state(bufnr).zebra_rows
  M.set_zebra_rows(bufnr, next_val)
  vim.notify("super-datatables: Editor alternating row shading " .. (next_val and "ON" or "OFF"), vim.log.levels.INFO)
  return next_val
end

--- Compute rainbow spans for a single CSV/TSV line
function M.compute_csv_line_highlights(line, delim, palette_len)
  if csv_parser.is_comment_line(line) then
    return { { 0, #line, "SuperDtComment" } }
  end
  local field_spans = csv_parser.scan_field_spans(line, delim)
  local spans = {}
  for _, fs in ipairs(field_spans) do
    local slot = color_slot(fs[3], palette_len)
    spans[#spans + 1] = { fs[1], fs[2], "SuperDtEditRainbow" .. slot }
  end
  return spans
end

--- Compute rainbow spans + ending depth for a single JSON/JSONC/JSONL line
function M.compute_json_line_highlights(line, start_depth, palette_len)
  local spans = {}
  local len = #line
  local depth = math.max(0, start_depth or 0)
  if len == 0 then
    return spans, depth
  end

  local i = 1
  local in_str, escaped, str_start = false, false, nil
  local brackets, keys, commas = {}, {}, {}
  local min_key_depth = nil

  while i <= len do
    local b = line:byte(i)
    if in_str then
      if escaped then
        escaped = false
      elseif b == 92 then
        escaped = true
      elseif b == 34 then
        in_str = false
        local str_end = i
        local j = i + 1
        while j <= len and (line:byte(j) == 32 or line:byte(j) == 9) do
          j = j + 1
        end
        if j <= len and line:byte(j) == 58 then
          local kd = math.max(1, depth)
          keys[#keys + 1] = { s0 = str_start - 1, e0 = str_end, depth = kd, colon_pos = j }
          if not min_key_depth or kd < min_key_depth then min_key_depth = kd end
        end
        str_start = nil
      end
    else
      if b == 34 then
        in_str, escaped, str_start = true, false, i
      elseif b == 47 and i < len and line:byte(i + 1) == 47 then
        break
      elseif b == 123 or b == 91 then
        depth = depth + 1
        brackets[#brackets + 1] = { col0 = i - 1, depth = depth, is_close = false }
      elseif b == 125 or b == 93 then
        local d = math.max(1, depth)
        brackets[#brackets + 1] = { col0 = i - 1, depth = d, is_close = true }
        depth = math.max(0, depth - 1)
      elseif b == 44 then
        commas[#commas + 1] = { col0 = i - 1, depth = math.max(1, depth) }
      end
    end
    i = i + 1
  end

  local top_keys = {}
  if min_key_depth then
    for _, k in ipairs(keys) do
      if k.depth == min_key_depth then
        top_keys[#top_keys + 1] = k
      end
    end
  end

  if #top_keys >= 2 then
    -- JSONL / compact object: rainbow columns per field
    for idx, k in ipairs(top_keys) do
      local next_k = top_keys[idx + 1]
      local field_end = len
      if next_k then
        local limit = next_k.s0
        for c_i = #commas, 1, -1 do
          local cm = commas[c_i]
          if cm.depth == min_key_depth and cm.col0 < limit and cm.col0 >= k.colon_pos then
            limit = cm.col0
            break
          end
        end
        field_end = limit
      else
        for b_i = #brackets, 1, -1 do
          local br = brackets[b_i]
          if br.is_close and br.depth == min_key_depth and br.col0 >= k.colon_pos then
            field_end = br.col0
            break
          end
        end
      end
      if field_end > k.s0 then
        spans[#spans + 1] = { k.s0, field_end, "SuperDtEditRainbow" .. color_slot(idx, palette_len) }
      end
    end
    for _, br in ipairs(brackets) do
      if br.depth <= min_key_depth then
        spans[#spans + 1] = { br.col0, br.col0 + 1, "SuperDtEditRainbow" .. color_slot(br.depth, palette_len) }
      end
    end
    return spans, depth
  end

  for _, br in ipairs(brackets) do
    spans[#spans + 1] = { br.col0, br.col0 + 1, "SuperDtEditRainbow" .. color_slot(br.depth, palette_len) }
  end
  for _, k in ipairs(keys) do
    spans[#spans + 1] = { k.s0, k.e0, "SuperDtEditRainbow" .. color_slot(k.depth, palette_len) }
  end
  return spans, depth
end

local function get_csv_delim(bufnr)
  local tick = vim.api.nvim_buf_get_changedtick(bufnr)
  local c = delim_cache[bufnr]
  if c and c.tick == tick then
    return c.delim
  end
  local name = (vim.api.nvim_buf_get_name(bufnr) or ""):lower()
  local ft = (vim.bo[bufnr].filetype or ""):lower()
  local delim
  if ft == "tsv" or name:match("%.tsv$") then
    delim = "\t"
  else
    local sample = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, 15, false), "\n")
    delim = csv_parser.detect_delimiter(sample)
  end
  delim_cache[bufnr] = { tick = tick, delim = delim }
  return delim
end

local function get_json_depths(bufnr)
  if vim.api.nvim_buf_line_count(bufnr) > MAX_EXACT_DEPTH_LINES then
    return nil
  end
  local tick = vim.api.nvim_buf_get_changedtick(bufnr)
  local c = depth_cache[bufnr]
  if c and c.tick == tick then
    return c.depths
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local depths = {}
  local depth = 0
  for r = 1, #lines do
    depths[r] = depth
    local line = lines[r]
    local in_str, esc = false, false
    local len = #line
    for i = 1, len do
      local b = line:byte(i)
      if in_str then
        if esc then esc = false
        elseif b == 92 then esc = true
        elseif b == 34 then in_str = false end
      else
        if b == 34 then in_str = true
        elseif b == 47 and i < len and line:byte(i + 1) == 47 then break
        elseif b == 123 or b == 91 then depth = depth + 1
        elseif b == 125 or b == 93 then depth = math.max(0, depth - 1) end
      end
    end
  end
  depth_cache[bufnr] = { tick = tick, depths = depths }
  return depths
end

function M.attach()
  highlights.ensure_synced()

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = AUG,
    callback = function(ev)
      buf_overrides[ev.buf] = nil
      delim_cache[ev.buf] = nil
      depth_cache[ev.buf] = nil
    end,
  })

  if provider_registered then
    return
  end
  provider_registered = true

  vim.api.nvim_set_decoration_provider(NS, {
    on_win = function(_, win, buf, _, _)
      local kind = M.detect_buffer_kind(buf)
      if not kind then
        win_state[win] = nil
        return false
      end
      local st = M.get_state(buf)
      if not st.rainbow and not st.zebra_rows then
        win_state[win] = nil
        return false
      end
      highlights.ensure_synced()
      win_state[win] = {
        buf = buf,
        kind = kind,
        rainbow = st.rainbow,
        zebra_rows = st.zebra_rows,
        palette_len = math.max(1, highlights.num_editor_rainbow or 10),
        delim = (kind == "csv" and st.rainbow) and get_csv_delim(buf) or nil,
        depths = (kind == "json" and st.rainbow) and get_json_depths(buf) or nil,
      }
      return true
    end,
    on_line = function(_, win, buf, row)
      local ws = win_state[win]
      if not ws or ws.buf ~= buf then
        return
      end

      if ws.zebra_rows and (row % 2 == 1) then
        pcall(vim.api.nvim_buf_set_extmark, buf, NS, row, 0, {
          line_hl_group = "SuperDtEditRowAlt",
          priority = 20,
          ephemeral = true,
        })
      end

      if ws.rainbow then
        local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
        if line and line ~= "" then
          local spans
          if ws.kind == "csv" then
            spans = M.compute_csv_line_highlights(line, ws.delim, ws.palette_len)
          else
            local sw = vim.bo[buf].shiftwidth
            local indent_d = math.floor(#(line:match("^(%s*)") or "") / math.max(1, (sw and sw > 0) and sw or 2))
            local start_d = (ws.depths and ws.depths[row + 1]) or indent_d
            spans = M.compute_json_line_highlights(line, start_d, ws.palette_len)
          end
          for _, sp in ipairs(spans) do
            pcall(vim.api.nvim_buf_set_extmark, buf, NS, row, sp[1], {
              end_col = sp[2],
              hl_group = sp[3],
              priority = 120,
              ephemeral = true,
            })
          end
        end
      end
    end,
  })
end

function M.clear_overrides()
  buf_overrides = {}
  delim_cache = {}
  depth_cache = {}
end

return M
