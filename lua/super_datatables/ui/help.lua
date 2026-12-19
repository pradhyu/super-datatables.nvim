-- Contextual colorful `?` Help & Examples modal for super-datatables.nvim.

local M = {}

local NS = vim.api.nvim_create_namespace("super_datatables_help")
local AUG = vim.api.nvim_create_augroup("SuperDatatablesHelpColors", { clear = true })

local TOPIC_ORDER = { "table", "sql", "autofilter", "editor", "global" }

local TOPICS = {
  table = {
    title = "Unified 2D DataTable View (CSV / TSV / JSON / JSONL / Parquet)",
    lines = {
      "NAVIGATION",
      "  h / j / k / l, Arrows     Move cell cursor across columns & rows",
      "  <Tab> / <S-Tab>           Next / previous column",
      "  0 / $                     First / last column",
      "  gg / G                    First row / last row",
      "  <C-d> / <C-u>             Half-page down / up",
      "  gc                        Fuzzy jump to any column",
      "",
      "VISUAL STYLE & LAYOUT",
      "  gr                        Toggle 10-color Rainbow Columns",
      "  gz                        Toggle Alternating Row Backgrounds (Zebra Rows)",
      "  gm                        Toggle Numeric Column Heatmap (Low / Mid / High)",
      "  gB / gA                   Cycle Border Style (unicode/ascii/rounded/heavy) / Toggle ASCII",
      "  gp / gh / gH              Pin (freeze) column / Hide column / Unhide all columns",
      "",
      "FILTERING & SORTING",
      "  f                         Open Excel-style AutoFilter (values + counts + expressions)",
      "  fv / fx                   Quick filter: == current cell / != current cell",
      "  /                         Global case-insensitive search across ALL columns",
      "  F / <C-f>                 Clear filter on current column / Clear ALL filters",
      "  s / S                     Sort Ascending ▲ / Descending ▼",
      "",
      "COPY-ON-WRITE EDITING (CSV / TSV)",
      "  e                         Edit active cell value in-place (Copy-on-Write)",
      "  u / <C-r>                 Undo / Redo cell edit",
      "  w                         Atomically save edited CSV/TSV to disk (preserves # comments)",
      "",
      "JSON NESTING, ANALYTICS & EXPORT",
      "  U / <CR>                  UNNEST [LIST] column (or open Record Card on scalar cells)",
      "  <BS>                      Pop back from UNNEST / SQL drill-down stack",
      "  d / D / R / K             Adjust STRUCT flatten depth / Switch root array / Inspect cell",
      "  gv / gs                   Value Frequency histogram / SUMMARIZE statistical profile",
      "  gq / gQ                   Toggle docked SQL bar above table / Floating SQL Playground",
      "  gt                        Interactive Markdown / ASCII / Unicode Table Preview Float",
      "  ym / ya / yu              Yank visible rows as Markdown / ASCII / Unicode table",
      "  X                         Export dataset via COPY TO (.csv / .parquet / .json / .jsonl)",
      "  ? / q                     Toggle this help / Close Table View",
    },
  },

  sql = {
    title = "Live DuckDB SQL Bar & Playground (gq / gQ / <leader>Ds)",
    lines = {
      "DOCKED SQL BAR ABOVE TABLE (gq)",
      "  <CR> / <C-s>              Run SQL or shorthand filter & update table immediately",
      "  <C-r>                     Reset table back to full unfiltered dataset",
      "  <Tab> / q / gq            Jump back to table / Hide SQL bar",
      "  Shorthand examples:       state=FL   |   state = 'FL' AND amount > 500",
      "",
      "FLOATING SQL PLAYGROUND (gQ / <leader>Ds)",
      "  (typing in Insert mode)   Auto-runs live 180ms after you pause typing",
      "  <CR> (Normal)             Run immediately & save to history",
      "  <Tab>                     Switch focus between SQL editor & output pane",
      "  <C-t> / <C-j>             Toggle output view: Rainbow/Zebra ASCII Table / JSON",
      "  <C-o>                     Promote SQL result into full interactive 2D Table View",
      "  <C-y> / <C-w>             Yank output / Export result via COPY TO (.csv/.parquet/.json)",
      "  <C-p> / <C-n> (Insert)    Previous / next query in session history",
      "",
      "SQL EXAMPLES",
      '  SELECT * FROM flat_data WHERE "patient.state" = \'FL\' ORDER BY amount DESC LIMIT 50',
      "  SELECT region, COUNT(*) AS n, ROUND(SUM(amount), 2) AS total FROM flat_data GROUP BY ALL",
      "  SELECT _file, COUNT(*) AS rows FROM flat_data GROUP BY ALL ORDER BY _file",
    },
  },

  autofilter = {
    title = "AutoFilter, Frequency Histogram & SUMMARIZE",
    lines = {
      "AUTOFILTER POPUP (f)",
      "  <Space>                   Toggle checkbox [x] / [ ] for highlighted value",
      "  <CR>                      Apply selected values (or highlighted row if none checked)",
      "  e                         Enter custom filter expression",
      "  a / c                     Select all / Clear all checkboxes",
      "",
      "FILTER EXPRESSION EXAMPLES (press 'e')",
      "  > 500  /  <= 100          Numeric comparisons",
      "  = FL   /  != DENIED       Exact equality / exclusion",
      "  ~ ^CL-00[12]              Regular expression match",
      "  null   /  !null           Filter NULL / NOT NULL rows",
      "  alice                     Case-insensitive substring match",
    },
  },

  editor = {
    title = "Raw Data Buffer Highlights (CSV / TSV / JSON / JSONL)",
    lines = {
      "LIVE EPHEMERAL HIGHLIGHTING (ZERO LAG ON LARGE FILES)",
      "  CSV / TSV / DSV           RFC 4180 quote-aware 10-color Rainbow Columns + Zebra Rows",
      "  JSON / JSONC              Nesting-depth Rainbow Brackets & Keys + Zebra Rows",
      "  JSONL / NDJSON            Per-field Rainbow Columns on each JSON record + Zebra Rows",
      "",
      "TOGGLES IN ANY RAW DATA BUFFER OR TABLE VIEW",
      "  <leader>Dr                Toggle Rainbow Colors (:SuperData rainbow)",
      "  <leader>Dz                Toggle Alternating Row Backgrounds (:SuperData zebra)",
      "  <leader>Dv                Open current buffer in 2D DataTable View (:SuperData open)",
      "  <leader>Dm                Preview current buffer as Markdown/ASCII table (:SuperData preview)",
    },
  },

  global = {
    title = "Global Keymaps & Commands (:SuperData / :SuperDatatables)",
    lines = {
      "GLOBAL SHORTCUTS (<leader>D prefix)",
      "  <leader>Dh   :SuperData hub              Open SuperDatatables Action Hub picker",
      "  <leader>Dv   :SuperData open [path]      Open CSV/TSV/JSON/JSONL/Parquet in 2D Table View",
      "  <leader>Dg   :SuperData dir [dir] [glob] Load folder/glob of data files via DuckDB",
      "  <leader>Ds   :SuperData sql [query]      Open Live DuckDB SQL Playground",
      "  <leader>Dp   :SuperData profile          Dataset SUMMARIZE statistical profile",
      "  <leader>Dm   :SuperData preview [style]  Interactive Markdown/ASCII/Unicode table preview",
      "  <leader>Dy   :SuperData copy [style]     Copy current buffer/table as Markdown/ASCII table",
      "  <leader>Dx   :SuperData export [fmt]     Export CSV / Parquet / JSON / JSONL",
      "  <leader>Dw   :SuperData save             Atomically save CoW cell edits to CSV/TSV",
      "  <leader>Dr   :SuperData rainbow          Toggle Rainbow Colors (Table & Raw Editor)",
      "  <leader>Dz   :SuperData zebra            Toggle Alternating Row Backgrounds (Table & Editor)",
      "  <leader>D?   :SuperData help [topic]     Open this colorful Help & Examples cheatsheet",
      "               :SuperDatatablesReload      Hot-reload plugin modules & commands",
    },
  },
}

local function hl_fg(name, fallback)
  local ok, h = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
  return (ok and h and h.fg) or fallback
end

local function setup_highlights()
  local sec_colors = {
    hl_fg("DiagnosticInfo", 0x78a9ff),
    hl_fg("DiagnosticOk", 0x25be6a),
    hl_fg("DiagnosticWarn", 0xe0af68),
    hl_fg("DiagnosticError", 0xee5396),
    hl_fg("DiagnosticHint", 0x3ddbd9),
    hl_fg("Keyword", 0xbe95ff),
  }
  vim.api.nvim_set_hl(0, "SuperDtHelpTabActive", { bg = hl_fg("DiagnosticInfo", 0x2563eb), fg = 0x0b0f19, bold = true })
  vim.api.nvim_set_hl(0, "SuperDtHelpTab", { fg = hl_fg("Title", 0x7aa2f7), bold = true })
  vim.api.nvim_set_hl(0, "SuperDtHelpTitle", { fg = hl_fg("Title", 0x8cb6ff), bold = true })
  for idx, fg in ipairs(sec_colors) do
    vim.api.nvim_set_hl(0, "SuperDtHelpSection" .. idx, { fg = fg, bold = true })
  end
  vim.api.nvim_set_hl(0, "SuperDtHelpKey", { fg = hl_fg("Identifier", 0x7dcfff), bold = true })
  vim.api.nvim_set_hl(0, "SuperDtHelpSpecialKey", { fg = hl_fg("Constant", 0x5ae0df), bold = true })
  vim.api.nvim_set_hl(0, "SuperDtHelpCmd", { fg = hl_fg("Keyword", 0xbe95ff), bold = true })
  vim.api.nvim_set_hl(0, "SuperDtHelpNote", { fg = hl_fg("Comment", 0x7f889f), italic = true })
  vim.api.nvim_set_hl(0, "SuperDtHelpExample", { fg = hl_fg("DiagnosticOk", 0x9ece6a) })
  vim.api.nvim_set_hl(0, "SuperDtHelpMeta", { fg = hl_fg("FloatBorder", hl_fg("Comment", 0x6e6f70)) })
end

vim.api.nvim_create_autocmd("ColorScheme", {
  group = AUG,
  callback = setup_highlights,
})

function M.open(initial_topic)
  setup_highlights()

  local topic_idx = 1
  if initial_topic and TOPICS[initial_topic] then
    for idx, t in ipairs(TOPIC_ORDER) do
      if t == initial_topic then topic_idx = idx break end
    end
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "superdatatables-help"

  local w = math.min(98, math.floor(vim.o.columns * 0.88))
  local h = math.min(34, math.floor(vim.o.lines * 0.84))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = w,
    height = h,
    row = math.floor((vim.o.lines - h) / 2),
    col = math.floor((vim.o.columns - w) / 2),
    style = "minimal",
    border = "rounded",
    title = " 󰓫 SuperDatatables Help & Shortcuts ",
    title_pos = "center",
    zindex = 200,
  })
  vim.wo[win].wrap = false
  vim.wo[win].cursorline = true

  local function render()
    local topic = TOPICS[TOPIC_ORDER[topic_idx]]
    local tab_parts, tab_spans = {}, {}
    local col_pos = 2
    for idx, t in ipairs(TOPIC_ORDER) do
      local label = (idx == topic_idx) and ("[" .. t .. "]") or (" " .. t .. " ")
      tab_parts[#tab_parts + 1] = label
      tab_spans[#tab_spans + 1] = { start = col_pos, finish = col_pos + #label, active = (idx == topic_idx) }
      col_pos = col_pos + #label + 1
    end

    local lines = {
      "  " .. table.concat(tab_parts, " "),
      "  " .. string.rep("─", w - 4),
      "  " .. topic.title .. "   │   <Tab>/<S-Tab> switch │ q/?/<Esc> close",
      "  " .. string.rep("─", w - 4),
      "",
    }
    local hls = {
      { 1, 0, #lines[2], "SuperDtHelpMeta" },
      { 2, 2, 2 + #topic.title, "SuperDtHelpTitle" },
      { 2, 2 + #topic.title, #lines[3], "SuperDtHelpMeta" },
      { 3, 0, #lines[4], "SuperDtHelpMeta" },
    }
    for _, ts in ipairs(tab_spans) do
      hls[#hls + 1] = { 0, ts.start, ts.finish, ts.active and "SuperDtHelpTabActive" or "SuperDtHelpTab" }
    end

    local in_examples = false
    local sec_idx = 0
    for _, raw in ipairs(topic.lines) do
      local line = "  " .. raw
      local row = #lines
      lines[#lines + 1] = line
      if raw:match("^[A-Z][A-Z0-9 ,&/%-%(%)]+$") then
        sec_idx = (sec_idx % 6) + 1
        hls[#hls + 1] = { row, 2, #line, "SuperDtHelpSection" .. sec_idx }
        in_examples = raw:find("EXAMPLE", 1, true) ~= nil
      elseif in_examples then
        hls[#hls + 1] = { row, 2, #line, "SuperDtHelpExample" }
      else
        local key_end = line:find("  ", 4, true)
        if key_end then
          hls[#hls + 1] = { row, 2, key_end, "SuperDtHelpKey" }
          local seg = line:sub(3, key_end)
          local p = 1
          while true do
            local s, e = seg:find("<[^>]+>", p)
            if not s then break end
            hls[#hls + 1] = { row, 2 + s - 1, 2 + e, "SuperDtHelpSpecialKey" }
            p = e + 1
          end
          local cs, ce = line:find(":SuperData[%w_%-]*", key_end)
          if cs then
            hls[#hls + 1] = { row, cs - 1, ce, "SuperDtHelpCmd" }
          end
          local np = key_end
          while true do
            local s, e = line:find("%b()", np)
            if not s then break end
            hls[#hls + 1] = { row, s - 1, e, "SuperDtHelpNote" }
            np = e + 1
          end
        end
      end
    end

    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    vim.api.nvim_buf_clear_namespace(buf, NS, 0, -1)
    for _, hl in ipairs(hls) do
      pcall(vim.api.nvim_buf_add_highlight, buf, NS, hl[4], hl[1], hl[2], hl[3])
    end
  end

  render()

  local function close()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end
  vim.keymap.set("n", "q", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "?", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "<Tab>", function() topic_idx = (topic_idx % #TOPIC_ORDER) + 1; render() end, { buffer = buf, silent = true })
  vim.keymap.set("n", "<S-Tab>", function() topic_idx = ((topic_idx - 2) % #TOPIC_ORDER) + 1; render() end, { buffer = buf, silent = true })
  vim.keymap.set("n", "l", function() topic_idx = (topic_idx % #TOPIC_ORDER) + 1; render() end, { buffer = buf, silent = true })
  vim.keymap.set("n", "h", function() topic_idx = ((topic_idx - 2) % #TOPIC_ORDER) + 1; render() end, { buffer = buf, silent = true })

  return win
end

return M
