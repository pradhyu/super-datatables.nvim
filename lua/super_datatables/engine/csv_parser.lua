-- Fast pure-Lua RFC 4180 CSV/TSV/DSV parser, delimiter detector, field-span scanner,
-- comment-line handler, and atomic Copy-on-Write encoder.

local config = require("super_datatables.config")

local M = {}

local excel_col_cache = {}

function M.col_to_excel(idx)
  local cached = excel_col_cache[idx]
  if cached then
    return cached
  end
  local s = ""
  local n = idx
  while n > 0 do
    local rem = (n - 1) % 26
    s = string.char(65 + rem) .. s
    n = math.floor((n - 1) / 26)
  end
  if idx and idx > 0 and idx <= 2048 then
    excel_col_cache[idx] = s
  end
  return s
end

local function get_comment_patterns()
  local cchar = config.get_csv_comment_char()
  local pats = {}
  local fbytes = {}
  if type(cchar) == "table" then
    for _, p in ipairs(cchar) do
      if type(p) == "string" and p ~= "" then
        pats[#pats + 1] = "^%s*" .. vim.pesc(p)
        fbytes[string.byte(p, 1)] = true
      end
    end
  elseif type(cchar) == "string" and cchar ~= "" then
    pats[#pats + 1] = "^%s*" .. vim.pesc(cchar)
    fbytes[string.byte(cchar, 1)] = true
  end
  return pats, fbytes
end

function M.is_comment_line(line)
  if not line or line == "" then
    return false
  end
  local pats, fbytes = get_comment_patterns()
  if #pats == 0 then
    return false
  end
  local b1 = string.byte(line, 1)
  if b1 ~= 32 and b1 ~= 9 and not fbytes[b1] then
    return false
  end
  for i = 1, #pats do
    if line:find(pats[i]) ~= nil then
      return true
    end
  end
  return false
end

function M.detect_delimiter(sample)
  local first_line = nil
  for l in (sample or ""):gmatch("[^\r\n]+") do
    if l ~= "" and not M.is_comment_line(l) then
      first_line = l
      break
    end
  end
  first_line = first_line or (sample or ""):match("^([^\r\n]+)") or ""
  local candidates = { ",", "\t", "|", ";" }
  local best_delim = (config.options.csv and config.options.csv.default_delimiter) or ","
  local best_count = 0
  for _, d in ipairs(candidates) do
    local cnt = 0
    local in_quote = false
    for i = 1, #first_line do
      local ch = first_line:sub(i, i)
      if ch == '"' then
        in_quote = not in_quote
      elseif not in_quote and ch == d then
        cnt = cnt + 1
      end
    end
    if cnt > best_count then
      best_count = cnt
      best_delim = d
    end
  end
  return best_delim
end

--- Parse a single RFC 4180 CSV line into an array of field strings
function M.parse_line(line, delim)
  delim = delim or ","
  local fields = {}
  local len = #line
  if len > 0 and string.byte(line, len) == 13 then
    line = line:sub(1, len - 1)
    len = len - 1
  end
  if len == 0 then
    return { "" }
  end

  local i = 1
  local field_idx = 1
  local delim_byte = string.byte(delim, 1)
  local quote_byte = 34 -- '"'

  while i <= len do
    local b = string.byte(line, i)
    if b == quote_byte then
      i = i + 1
      local run_start = i
      local chunks = nil
      while i <= len do
        if string.byte(line, i) == quote_byte then
          if i + 1 <= len and string.byte(line, i + 1) == quote_byte then
            chunks = chunks or {}
            chunks[#chunks + 1] = line:sub(run_start, i)
            i = i + 2
            run_start = i
          else
            break
          end
        else
          i = i + 1
        end
      end
      if chunks then
        if run_start < i then
          chunks[#chunks + 1] = line:sub(run_start, i - 1)
        end
        fields[field_idx] = table.concat(chunks)
      else
        fields[field_idx] = line:sub(run_start, i - 1)
      end
      if i <= len and string.byte(line, i) == quote_byte then
        i = i + 1
      end
      field_idx = field_idx + 1
      while i <= len and string.byte(line, i) ~= delim_byte do
        i = i + 1
      end
      if i <= len and string.byte(line, i) == delim_byte then
        i = i + 1
        if i > len then
          fields[field_idx] = ""
          field_idx = field_idx + 1
        end
      end
    else
      local start = i
      while i <= len and string.byte(line, i) ~= delim_byte do
        i = i + 1
      end
      fields[field_idx] = line:sub(start, i - 1)
      field_idx = field_idx + 1
      if i <= len and string.byte(line, i) == delim_byte then
        i = i + 1
        if i > len then
          fields[field_idx] = ""
          field_idx = field_idx + 1
        end
      end
    end
  end
  return fields
end

--- Scan 0-indexed byte spans `{ start_col, end_col, col_idx }` for each RFC 4180 field on a line
--- (used by raw CSV/TSV rainbow editor highlighting)
function M.scan_field_spans(line, delim)
  delim = delim or ","
  local spans = {}
  local len = #line
  if len == 0 then
    return spans
  end
  local delim_byte = string.byte(delim, 1)
  local quote_byte = 34

  local i = 1
  local col_idx = 1
  while i <= len do
    local f_start = i - 1
    if string.byte(line, i) == quote_byte then
      i = i + 1
      while i <= len do
        if string.byte(line, i) == quote_byte then
          if i + 1 <= len and string.byte(line, i + 1) == quote_byte then
            i = i + 2
          else
            i = i + 1
            break
          end
        else
          i = i + 1
        end
      end
      while i <= len and string.byte(line, i) ~= delim_byte do
        i = i + 1
      end
    else
      while i <= len and string.byte(line, i) ~= delim_byte do
        i = i + 1
      end
    end
    local f_end = i - 1
    if f_end > f_start then
      spans[#spans + 1] = { f_start, f_end, col_idx }
    end
    if i <= len and string.byte(line, i) == delim_byte then
      i = i + 1
    end
    col_idx = col_idx + 1
  end
  return spans
end

local encode_pat_cache = {}

--- Encode an array of values into an RFC 4180 CSV line
function M.encode_line(values, delim)
  delim = delim or ","
  local pat = encode_pat_cache[delim]
  if not pat then
    pat = '["\r\n' .. vim.pesc(delim) .. "]"
    encode_pat_cache[delim] = pat
  end
  local out = {}
  for i = 1, #values do
    local v = values[i]
    local s = (v == nil or v == vim.NIL) and "" or tostring(v)
    if s:find(pat) then
      out[i] = '"' .. s:gsub('"', '""') .. '"'
    else
      out[i] = s
    end
  end
  return table.concat(out, delim)
end

--- Parse full CSV lines preserving comment lines & header metadata (for Lua fallback + CoW save)
function M.parse_lines(raw_lines, opts)
  opts = opts or {}
  local comments = {}
  local data_lines = {}
  local header_line = nil
  local data_row_idx = 0

  for file_lnum, raw in ipairs(raw_lines or {}) do
    local clean = raw:gsub("\r$", "")
    if M.is_comment_line(clean) then
      comments[#comments + 1] = {
        line_num = file_lnum,
        text = clean,
        before_header = (header_line == nil),
        after_rowid = data_row_idx,
      }
    elseif clean ~= "" then
      if not header_line then
        header_line = clean
      else
        data_row_idx = data_row_idx + 1
        data_lines[data_row_idx] = { rowid = data_row_idx, file_line = file_lnum, text = clean }
      end
    end
  end

  local sample = { header_line or "" }
  for i = 1, math.min(5, #data_lines) do
    sample[#sample + 1] = data_lines[i].text
  end
  local delim = opts.delimiter or M.detect_delimiter(table.concat(sample, "\n"))
  local headers = M.parse_line(header_line or "col_1", delim)
  local num_cols = #headers
  for c = 1, num_cols do
    if headers[c] == "" then
      headers[c] = "col_" .. c
    end
  end

  local rows = {}
  for i, item in ipairs(data_lines) do
    local vals = M.parse_line(item.text, delim)
    local row_obj = { _rowid = item.rowid }
    for c = 1, num_cols do
      local v = vals[c]
      row_obj[headers[c]] = (v ~= nil and v ~= "") and v or nil
    end
    rows[i] = row_obj
  end

  return {
    delim = delim,
    headers = headers,
    rows = rows,
    comments = comments,
  }
end

--- Atomically write CSV rows back to disk, preserving `#` comments at their original positions
function M.write_csv_atomic(filepath, headers, rows, opts)
  opts = opts or {}
  local delim = opts.delim or ","
  local comments = opts.comments or {}

  local out = {}
  local comments_by_after = {}
  for _, cm in ipairs(comments) do
    if cm.before_header then
      out[#out + 1] = cm.text
    else
      local k = cm.after_rowid or 0
      comments_by_after[k] = comments_by_after[k] or {}
      comments_by_after[k][#comments_by_after[k] + 1] = cm.text
    end
  end

  out[#out + 1] = M.encode_line(headers, delim)
  if comments_by_after[0] then
    for _, t in ipairs(comments_by_after[0]) do
      out[#out + 1] = t
    end
  end

  for idx, row in ipairs(rows) do
    local vals = {}
    for c, h in ipairs(headers) do
      vals[c] = row[h]
    end
    out[#out + 1] = M.encode_line(vals, delim)
    local rid = row._rowid or idx
    if comments_by_after[rid] then
      for _, t in ipairs(comments_by_after[rid]) do
        out[#out + 1] = t
      end
    end
  end

  local full = vim.fn.fnamemodify(filepath, ":p")
  local tmp = full .. ".super_dt.tmp"
  local ok_w, err_w = pcall(vim.fn.writefile, out, tmp)
  if not ok_w then
    return false, tostring(err_w)
  end
  local ok_ren, err_ren = os.rename(tmp, full)
  if not ok_ren then
    pcall(os.remove, tmp)
    return false, tostring(err_ren)
  end
  return true, nil
end

return M
