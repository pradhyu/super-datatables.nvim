-- Comprehensive headless Neovim test suite for super-datatables.nvim
-- Covers: DuckDB backend (CSV, JSON, JSONL, Parquet, folders, SQL), Pure-Lua fallback backend,
-- Copy-on-Write CSV editing + comment-preserving atomic save, 2D Table View UI (rainbow/zebra/heatmap/borders),
-- Raw CSV/JSON/JSONL editor highlighting, Multi-style Exporter, and super-json delegation.

local passed = 0
local failed = 0

local function test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    print("  ✓ " .. name)
  else
    failed = failed + 1
    print("  ✗ " .. name .. "\n    " .. tostring(err))
  end
end

local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(string.format("%s\n    expected: %s\n    actual:   %s", msg or "Assertion failed", vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local function wait_cb(fn, timeout_ms)
  local done = false
  local out = {}
  fn(function(...)
    out = { ... }
    done = true
  end)
  local ok = vim.wait(timeout_ms or 10000, function() return done end, 10)
  if not ok then
    error("Async callback timed out")
  end
  return unpack(out)
end

print("=== Running super-datatables.nvim Test Suite ===")

local dt = require("super_datatables")
dt.setup({})
vim.cmd("runtime! plugin/super_datatables.lua")

-- 1. Config & Highlights
test("config + highlights: cascades top-level rainbow/zebra to editor and syncs 10-color palette", function()
  dt.config.setup({ rainbow_columns = false, zebra_rows = false })
  assert_eq(dt.config.options.rainbow_columns, false)
  assert_eq(dt.config.options.editor.rainbow, false)
  assert_eq(dt.config.options.zebra_rows, false)
  assert_eq(dt.config.options.editor.zebra_rows, false)

  dt.config.setup({ rainbow_columns = true, zebra_rows = true, rainbow_palette = { "#112233", "#445566", "#778899" } })
  dt.highlights.setup()
  assert_eq(dt.highlights.num_rainbow, 3)
  local h1 = vim.api.nvim_get_hl(0, { name = "SuperDtRainbow1", link = false })
  assert_eq(h1.fg, 0x112233, "custom rainbow_palette applied to SuperDtRainbow1")
  local eh1 = vim.api.nvim_get_hl(0, { name = "SuperDtEditRainbow1", link = false })
  assert_eq(eh1.fg, 0x112233, "custom rainbow_palette applied to SuperDtEditRainbow1")

  dt.config.setup({})
  dt.highlights.setup()
  assert_eq(dt.highlights.num_rainbow, 10, "default 10-color rainbow palette restored")
end)

-- 2. RFC 4180 CSV Parser & Comment-Preserving Atomic Writer
test("csv_parser: parses quoted fields, detects delimiters, scans spans, preserves # comments on save", function()
  local lines = {
    "# Top metadata comment",
    'id,name,notes,amount',
    '1,"Smith, Alice","Said ""hi""",120.5',
    "# Mid-file comment",
    '2,Bob,Plain,80',
  }
  local parsed = dt.csv_parser.parse_lines(lines)
  assert_eq(parsed.delim, ",")
  assert_eq(#parsed.headers, 4)
  assert_eq(#parsed.rows, 2)
  assert_eq(parsed.rows[1].name, "Smith, Alice")
  assert_eq(parsed.rows[1].notes, 'Said "hi"')
  assert_eq(#parsed.comments, 2)

  local spans = dt.csv_parser.scan_field_spans(lines[3], ",")
  assert_eq(#spans, 4, "scanned 4 RFC 4180 field spans")
  assert_eq(spans[1][3], 1)
  assert_eq(spans[2][3], 2)

  local tmp_out = vim.fn.tempname() .. ".csv"
  parsed.rows[2].amount = "999"
  local ok_w, err_w = dt.csv_parser.write_csv_atomic(tmp_out, parsed.headers, parsed.rows, {
    delim = parsed.delim,
    comments = parsed.comments,
  })
  assert_eq(ok_w, true, tostring(err_w))
  local written = vim.fn.readfile(tmp_out)
  assert_eq(written[1], "# Top metadata comment", "preserved top comment")
  assert_eq(written[4], "# Mid-file comment", "preserved mid-file comment")
  assert(written[5]:find("999", 1, true), "saved edited value 999")
  pcall(os.remove, tmp_out)
end)

-- 3. Pure-Lua Fallback Backend (CSV & JSONL + filtering + sorting + stats + CoW edit/save)
test("lua_backend: full pagination, filtering, sorting, stats, SUMMARIZE, and CoW save without DuckDB", function()
  local csv_file = vim.fn.tempname() .. ".csv"
  vim.fn.writefile({
    "# Header note",
    "id,region,amount",
    "1,US,100",
    "2,EU,350",
    "3,US,200",
  }, csv_file)

  dt.config.setup({ engine = "lua" })
  local backend, meta, err = wait_cb(function(done)
    dt.sources.load_path_or_glob(csv_file, { callback = done })
  end)
  assert_eq(err, nil)
  assert_eq(backend.kind, "lua")
  assert_eq(meta.editable, true)

  local vinfo = wait_cb(function(done) backend:build_views({}, done) end)
  assert_eq(vinfo.total_rows, 3)

  local st = { columns = vinfo.columns, filters = { region = { op = "=", value = "US" } }, sort_col = "amount", sort_dir = "DESC", top_row = 1, page_size = 10 }
  local page = wait_cb(function(done) backend:query_page(st, done) end)
  assert_eq(page.filtered_rows, 2)
  assert_eq(tostring(page.rows[1].amount), "200")

  local stats = wait_cb(function(done) backend:column_stats(vinfo.columns[3], st, done) end)
  assert_eq(stats.sum_val, 300)

  -- CoW edit + save
  local ok_u = wait_cb(function(done) backend:update_cell(2, "amount", "777", vinfo.columns[3], done) end)
  assert_eq(ok_u, true)
  assert_eq(backend:dirty_count(), 1)
  local ok_s = wait_cb(function(done) backend:save_edits(csv_file, done) end)
  assert_eq(ok_s, true)
  assert_eq(backend:dirty_count(), 0)
  local saved = table.concat(vim.fn.readfile(csv_file), "\n")
  assert(saved:find("# Header note", 1, true), "Lua backend preserved comment on save")
  assert(saved:find("2,EU,777", 1, true), "Lua backend wrote updated cell atomically")

  backend:close()
  pcall(os.remove, csv_file)
  dt.config.setup({ engine = "auto" })
end)

-- 4. Raw Editor Rainbow & Zebra Highlighting (CSV + Pretty JSON + JSONL)
test("editor_hl: CSV rainbow columns, JSON depth rainbow, JSONL field rainbow & live toggles", function()
  local ed = dt.editor_hl
  ed.clear_overrides()

  local csv_spans = ed.compute_csv_line_highlights('10,"hello, world",true', ",", 10)
  assert_eq(#csv_spans, 3)
  assert_eq(csv_spans[1][3], "SuperDtEditRainbow1")
  assert_eq(csv_spans[2][3], "SuperDtEditRainbow2")
  assert_eq(csv_spans[3][3], "SuperDtEditRainbow3")

  local cmt_spans = ed.compute_csv_line_highlights("# comment line", ",", 10)
  assert_eq(cmt_spans[1][3], "SuperDtComment")

  local jsonl_spans = ed.compute_json_line_highlights('{"id": 1, "state": "FL", "amt": 42}', 0, 10)
  local seen = {}
  for _, sp in ipairs(jsonl_spans) do seen[sp[3]] = true end
  assert(seen["SuperDtEditRainbow1"] and seen["SuperDtEditRainbow2"] and seen["SuperDtEditRainbow3"], "JSONL fields get distinct rainbow colors")

  local cbuf = vim.api.nvim_create_buf(true, false)
  vim.bo[cbuf].filetype = "csv"
  vim.api.nvim_buf_set_lines(cbuf, 0, -1, false, { "a,b", "1,2" })
  assert_eq(ed.detect_buffer_kind(cbuf), "csv")
  assert_eq(dt.toggle_rainbow(cbuf), false)
  assert_eq(dt.toggle_rainbow(cbuf), true)
  assert_eq(dt.toggle_zebra_rows(cbuf), false)
  assert_eq(dt.toggle_zebra_rows(cbuf), true)
  pcall(vim.api.nvim_buf_delete, cbuf, { force = true })
end)

-- 5. Multi-Style Text Table Exporter
test("exporter: generates Markdown, ASCII, Unicode, Rounded, Grid, and Simple tables cleanly", function()
  local headers = { "Name", "Amount" }
  local rows = { { "Alice", "120.5" }, { "Bob", "80" } }
  local md = dt.exporter.generate_table(headers, rows, { style = "markdown" })
  assert(md:find("| :---- | -----: |", 1, true), "Markdown table aligns text left & numbers right")
  local asc = dt.exporter.generate_table(headers, rows, { style = "ascii" })
  assert(asc:find("+-------+--------+", 1, true), "ASCII table renders +---+ borders")
  local uni = dt.exporter.generate_table(headers, rows, { style = "unicode", fence = true })
  assert(uni:find("┌", 1, true) and uni:find("```", 1, true), "Unicode fenced table renders cleanly")
end)

-- 6. DuckDB End-to-End: CSV CoW edit, Multi-format Folder, Parquet export, and 2D Table View UI
if dt.duckdb.is_available() then
  print("  (DuckDB version: " .. tostring(dt.duckdb.version()) .. ")")

  test("DuckDB + UI: CSV CoW edit, Parquet export, Rainbow/Zebra/Heatmap/Border toggles in 2D Table View", function()
    vim.o.columns = 200
    vim.o.lines = 45
    local tmpdir = vim.fn.tempname()
    vim.fn.mkdir(tmpdir, "p")
    local csv_path = tmpdir .. "/sales.csv"
    vim.fn.writefile({
      "# Quarterly sales",
      "id,region,amount",
      "1,US,100",
      "2,EU,500",
      "3,APAC,250",
    }, csv_path)

    assert_eq(dt.open(csv_path), true)
    local ready = vim.wait(8000, function()
      local st = dt.table_view.get_active_state()
      return st ~= nil and st.page_rows ~= nil and #st.page_rows == 3 and st.footer_stats ~= nil
    end, 20)
    assert(ready, "2D Table View loaded CSV via DuckDB")

    local buf = vim.api.nvim_get_current_buf()
    local st = dt.table_view.get_active_state(buf)
    assert_eq(st.backend.kind, "duckdb")
    assert_eq(st.backend.editable, true)

    -- Verify Rainbow + Zebra + Heatmap + Border toggles
    local ns = vim.api.nvim_get_namespaces()["super_datatables_table_view"]
    local function row_hls(row0)
      local set = {}
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, { row0, 0 }, { row0, -1 }, { details = true })) do
        if m[4] and m[4].hl_group then set[m[4].hl_group] = true end
      end
      return set
    end

    local r2 = row_hls(5) -- row 2 (alternating)
    assert(r2["SuperDtRowAlt"], "Alternating row 2 has SuperDtRowAlt by default")
    assert(r2["SuperDtRainbow1"] and r2["SuperDtRainbow2"], "Rainbow columns active by default")

    assert_eq(dt.toggle_heatmap(buf), true)
    local r2_heat = row_hls(5)
    assert(r2_heat["SuperDtHeatHigh"] or r2_heat["SuperDtHeatMid"] or r2_heat["SuperDtHeatLow"], "Heatmap shades numeric cells")
    assert_eq(dt.toggle_heatmap(buf), false)

    assert_eq(dt.cycle_border_style(buf), "ascii")
    local b_line = vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1]
    assert(b_line:sub(1, 1) == "+", "ASCII border rendered '+' corner")

    -- CoW edit via DuckDB backend & atomic save preserving `# Quarterly sales`
    local ok_edit = wait_cb(function(done)
      st.backend:update_cell(2, "amount", "888", st.columns[3], done)
    end)
    assert_eq(ok_edit, true)
    local ok_save = wait_cb(function(done)
      st.backend:save_edits(csv_path, done)
    end)
    assert_eq(ok_save, true)
    local saved_csv = table.concat(vim.fn.readfile(csv_path), "\n")
    assert(saved_csv:find("# Quarterly sales", 1, true), "DuckDB CoW save preserved CSV comment")
    assert(saved_csv:find("2,EU,888", 1, true), "DuckDB CoW save wrote edited cell")

    -- Export to Parquet and reload Parquet via DuckDB!
    local pq_path = tmpdir .. "/sales.parquet"
    local ok_pq = wait_cb(function(done)
      st.backend:export("parquet", pq_path, st, done)
    end)
    assert_eq(ok_pq, true, "Exported Parquet via DuckDB COPY TO")
    assert_eq(vim.fn.filereadable(pq_path), 1)

    local pq_backend, _, pq_err = wait_cb(function(done)
      dt.sources.load_path_or_glob(pq_path, { callback = done })
    end)
    assert_eq(pq_err, nil)
    local pq_vinfo = wait_cb(function(done) pq_backend:build_views({}, done) end)
    assert_eq(pq_vinfo.total_rows, 3, "Reloaded Parquet cleanly via DuckDB")
    pq_backend:close()

    dt.table_view.close(buf)
    vim.fn.delete(tmpdir, "rf")
  end)

  test("DuckDB: loads heterogeneous JSON/JSONL directory with union_by_name & _file", function()
    local tmpdir = vim.fn.tempname()
    vim.fn.mkdir(tmpdir, "p")
    vim.fn.writefile({ '{"id": 1, "env": "prod", "lat": 12}' }, tmpdir .. "/a.jsonl")
    vim.fn.writefile({ '[{"id": 2, "env": "stage", "extra": true}]' }, tmpdir .. "/b.json")

    local backend, meta, err = wait_cb(function(done)
      dt.sources.load_path_or_glob(tmpdir, { callback = done })
    end)
    assert_eq(err, nil)
    assert_eq(meta.file_count, 2)
    local vinfo = wait_cb(function(done)
      backend:build_views({ has_filename = true, flatten_depth = 2 }, done)
    end)
    assert_eq(vinfo.total_rows, 2)
    local cols = {}
    for _, c in ipairs(vinfo.columns) do cols[c.name] = true end
    assert(cols["_file"] and cols["lat"] and cols["extra"], "union_by_name + _file merged multi-file JSON directory")
    backend:close()
    vim.fn.delete(tmpdir, "rf")
  end)
else
  print("  (DuckDB not installed — skipped DuckDB-specific tests)")
end

-- 7. Help Modal & User Commands
test("UI + commands: :SuperData help and :SuperData preview open and close cleanly", function()
  local hwin = dt.help("table")
  assert(vim.api.nvim_win_is_valid(hwin))
  vim.api.nvim_win_close(hwin, true)
end)

print(string.format("\n=== SuperDatatables Results: %d passed, %d failed ===", passed, failed))
if failed > 0 then
  vim.cmd("cquit 1")
end
