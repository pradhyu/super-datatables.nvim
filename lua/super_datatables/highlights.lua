-- Colorscheme-adapted highlights for super-datatables.nvim:
-- 10-color Rainbow palette, alternating zebra rows/columns, numeric heatmaps,
-- dirty CoW cell indicators, and raw editor highlights.

local config = require("super_datatables.config")

local M = {}

M._last_theme_sig = nil
M._autocmd_registered = false
M.num_rainbow = 10

local FALLBACK_DARK = {
  "#7aa2f7", -- 1: Sky Blue
  "#9ece6a", -- 2: Emerald Green
  "#ff9e64", -- 3: Tangerine Orange
  "#2ac3de", -- 4: Cyan Teal
  "#bb9af7", -- 5: Lavender Purple
  "#e0af68", -- 6: Amber Gold
  "#f7768e", -- 7: Coral Rose
  "#7dcfff", -- 8: Ice Aqua
  "#f5c2e7", -- 9: Orchid Pink
  "#73daca", -- 10: Mint Seafoam
}

local FALLBACK_LIGHT = {
  "#1d4ed8", -- 1: Royal Blue
  "#15803d", -- 2: Forest Green
  "#c2410c", -- 3: Burnt Orange
  "#0e7490", -- 4: Deep Cyan
  "#7e22ce", -- 5: Deep Violet
  "#b45309", -- 6: Warm Amber
  "#be123c", -- 7: Crimson
  "#0284c7", -- 8: Cerulean
  "#db2777", -- 9: Magenta
  "#0f766e", -- 10: Teal
}

local function int_to_hex(n)
  if type(n) ~= "number" then
    return nil
  end
  return string.format("#%06x", bit.band(n, 0xffffff))
end

local function hex_to_rgb(hex)
  if type(hex) ~= "string" then
    return nil
  end
  hex = hex:gsub("^#", "")
  if #hex ~= 6 then
    return nil
  end
  local r = tonumber(hex:sub(1, 2), 16)
  local g = tonumber(hex:sub(3, 4), 16)
  local b = tonumber(hex:sub(5, 6), 16)
  if not r or not g or not b then
    return nil
  end
  return r, g, b
end

local function clamp_byte(v)
  return math.max(0, math.min(255, math.floor(v + 0.5)))
end

local function rgb_to_hex(r, g, b)
  return string.format("#%02x%02x%02x", clamp_byte(r), clamp_byte(g), clamp_byte(b))
end

local function blend(fg_hex, bg_hex, alpha)
  if not fg_hex then
    return bg_hex
  end
  if not bg_hex then
    return fg_hex
  end
  local r1, g1, b1 = hex_to_rgb(fg_hex)
  local r2, g2, b2 = hex_to_rgb(bg_hex)
  if not r1 or not r2 then
    return fg_hex or bg_hex
  end
  return rgb_to_hex(
    r1 * alpha + r2 * (1 - alpha),
    g1 * alpha + g2 * (1 - alpha),
    b1 * alpha + b2 * (1 - alpha)
  )
end

local function luminance(hex)
  local r, g, b = hex_to_rgb(hex)
  if not r then
    return nil
  end
  return 0.299 * r + 0.587 * g + 0.114 * b
end

local function color_distance(h1, h2)
  local r1, g1, b1 = hex_to_rgb(h1)
  local r2, g2, b2 = hex_to_rgb(h2)
  if not r1 or not r2 then
    return 0
  end
  return math.sqrt((r1 - r2) ^ 2 + (g1 - g2) ^ 2 + (b1 - b2) ^ 2)
end

local function get_hl(name)
  local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
  if not ok or type(hl) ~= "table" then
    return {}
  end
  local fg = int_to_hex(hl.fg)
  local bg = int_to_hex(hl.bg)
  if hl.reverse or hl.standout then
    fg, bg = bg, fg
  end
  return { fg = fg, bg = bg, bold = hl.bold, italic = hl.italic }
end

local function pick_fg(...)
  for i = 1, select("#", ...) do
    local hl = get_hl(select(i, ...))
    if hl.fg then
      return hl.fg
    end
  end
  return nil
end

local function pick_bg(...)
  for i = 1, select("#", ...) do
    local hl = get_hl(select(i, ...))
    if hl.bg then
      return hl.bg
    end
  end
  return nil
end

local function current_theme_sig()
  local ok_n, n = pcall(vim.api.nvim_get_hl, 0, { name = "Normal", link = false })
  local ok_cl, cl = pcall(vim.api.nvim_get_hl, 0, { name = "CursorLine", link = false })
  local pal = config.options.rainbow_palette or (config.options.editor and config.options.editor.rainbow_palette)
  local pal_sig = type(pal) == "table" and table.concat(pal, ",") or ""
  return string.format(
    "%s:%s:%d:%d:%d:%s",
    vim.g.colors_name or "",
    vim.o.background or "",
    (ok_n and n and n.fg) or -1,
    (ok_n and n and n.bg) or -1,
    (ok_cl and cl and cl.bg) or -1,
    pal_sig
  )
end

function M.get_rainbow_palette(for_editor)
  local custom
  if for_editor then
    custom = (config.options.editor and config.options.editor.rainbow_palette) or config.options.rainbow_palette
  else
    custom = config.options.rainbow_palette or (config.options.editor and config.options.editor.rainbow_palette)
  end
  if type(custom) == "table" and #custom > 0 then
    return custom, true
  end

  local normal = get_hl("Normal")
  local bg_lum = luminance(normal.bg)
  local is_light = (bg_lum ~= nil) and (bg_lum > 140) or (vim.o.background == "light")
  local fallbacks = is_light and FALLBACK_LIGHT or FALLBACK_DARK

  local func_fg = pick_fg("Function", "@function", "Directory", "Title") or fallbacks[1]
  local str_fg = pick_fg("String", "@string", "DiagnosticOk") or fallbacks[2]
  local const_fg = pick_fg("Constant", "@constant", "Number") or fallbacks[3]
  local type_fg = pick_fg("Type", "@type", "Special") or fallbacks[4]
  local kw_fg = pick_fg("Keyword", "@keyword", "Statement") or fallbacks[5]
  local warn_fg = pick_fg("DiagnosticWarn", "WarningMsg") or fallbacks[6]
  local err_fg = pick_fg("DiagnosticError", "ErrorMsg") or fallbacks[7]
  local op_fg = pick_fg("Operator", "@operator", "DiagnosticHint") or fallbacks[8]

  local raw = {
    func_fg,
    str_fg,
    const_fg,
    type_fg,
    kw_fg,
    warn_fg,
    err_fg,
    op_fg,
    blend(kw_fg, err_fg, 0.50) or fallbacks[9],
    blend(str_fg, type_fg, 0.50) or fallbacks[10],
  }

  local out = {}
  for i = 1, 10 do
    local cand = raw[i] or fallbacks[i]
    if i > 1 and color_distance(cand, out[i - 1]) < 32 then
      cand = fallbacks[i]
    end
    out[i] = cand
  end
  return out, false
end

function M.ensure_synced()
  local sig = current_theme_sig()
  if M._last_theme_sig ~= sig then
    M.setup()
  end
end

function M.setup()
  local normal = get_hl("Normal")
  local bg_lum = luminance(normal.bg)
  local is_light = (bg_lum ~= nil) and (bg_lum > 140) or (vim.o.background == "light")

  local normal_fg = normal.fg or pick_fg("NormalFloat", "Title") or (is_light and "#1e293b" or "#cdd6f4")
  local base_bg = normal.bg or pick_bg("NormalFloat", "Pmenu", "CursorLine") or (is_light and "#f8fafc" or "#1a1b26")
  local surface_bg = pick_bg("NormalFloat", "Pmenu")
  if not surface_bg or color_distance(surface_bg, base_bg) > 85 then
    surface_bg = blend(normal_fg, base_bg, 0.05)
  end
  local cursorline_bg = pick_bg("CursorLine", "PmenuSel")
  if not cursorline_bg or color_distance(cursorline_bg, base_bg) < 8 or color_distance(cursorline_bg, base_bg) > 95 then
    cursorline_bg = blend(normal_fg, base_bg, is_light and 0.07 or 0.08)
  end

  local title_fg = pick_fg("Title", "Function", "Special") or (is_light and "#1d4ed8" or "#7aa2f7")
  local active_fg = pick_fg("CursorLineNr", "Statement", "Keyword") or title_fg
  local muted_fg = pick_fg("Comment", "NonText") or blend(normal_fg, base_bg, 0.45)
  local ok_fg = pick_fg("DiagnosticOk", "String") or (is_light and "#15803d" or "#9ece6a")
  local warn_fg = pick_fg("DiagnosticWarn", "WarningMsg", "Number") or (is_light and "#b45309" or "#e0af68")
  local err_fg = pick_fg("DiagnosticError", "ErrorMsg") or (is_light and "#be123c" or "#f7768e")
  local info_fg = pick_fg("DiagnosticInfo", "DiagnosticHint", "Title") or (is_light and "#0369a1" or "#7dcfff")
  local num_fg = pick_fg("Number", "Constant") or (is_light and "#c2410c" or "#ff9e64")
  local bool_fg = pick_fg("Boolean", "Keyword") or (is_light and "#7e22ce" or "#bb9af7")
  local nested_fg = pick_fg("Type", "Special") or (is_light and "#0e7490" or "#2ac3de")

  local hdr_bg = blend(cursorline_bg, base_bg, 0.60)
  local col_odd_bg = blend(cursorline_bg, base_bg, 0.30)
  local row_alt_bg = blend(cursorline_bg, base_bg, 0.50)
  local row_alt_col_odd_bg = blend(cursorline_bg, base_bg, 0.72)
  local cursor_row_bg = blend(title_fg, cursorline_bg, is_light and 0.12 or 0.16)
  local cursor_cell_bg = is_light and "#f59e0b" or "#e0af68"
  local cursor_cell_fg = "#15161e"

  local groups = {
    SuperDtBanner = { bg = surface_bg, fg = title_fg, bold = true },
    SuperDtHeader = { bg = hdr_bg, fg = title_fg, bold = true },
    SuperDtHeaderActive = { bg = "#2563eb", fg = "#ffffff", bold = true },
    SuperDtHeaderFiltered = { bg = is_light and "#bbf7d0" or "#065f46", fg = is_light and "#14532d" or "#6ee7b7", bold = true },
    SuperDtHeaderPinned = { bg = hdr_bg, fg = warn_fg, bold = true },
    SuperDtBorder = { fg = blend(muted_fg, base_bg, 0.60) },
    SuperDtBorderPinned = { fg = title_fg, bold = true },

    SuperDtColOdd = { bg = col_odd_bg },
    SuperDtRowAlt = { bg = row_alt_bg },
    SuperDtRowAltColOdd = { bg = row_alt_col_odd_bg },
    SuperDtEditRowAlt = { bg = row_alt_bg },

    SuperDtCursorRow = { bg = cursor_row_bg },
    SuperDtCursorCell = { bg = cursor_cell_bg, fg = cursor_cell_fg, bold = true },
    SuperDtCellModified = { bg = blend(warn_fg, base_bg, 0.25), fg = warn_fg, bold = true },

    SuperDtNum = { fg = num_fg },
    SuperDtBool = { fg = bool_fg, bold = true },
    SuperDtNull = { fg = muted_fg, italic = true },
    SuperDtNested = { fg = nested_fg },

    SuperDtHeatLow = { bg = blend(ok_fg, base_bg, 0.18), fg = ok_fg },
    SuperDtHeatMid = { bg = blend(warn_fg, base_bg, 0.20), fg = warn_fg },
    SuperDtHeatHigh = { bg = blend(err_fg, base_bg, 0.24), fg = err_fg, bold = true },

    SuperDtFooter = { bg = surface_bg, fg = info_fg, bold = true },
    SuperDtKeyHint = { fg = muted_fg },
    SuperDtComment = { fg = muted_fg, italic = true },
  }

  local tbl_pal = M.get_rainbow_palette(false)
  M.num_rainbow = #tbl_pal
  for idx, color in ipairs(tbl_pal) do
    groups["SuperDtRainbow" .. idx] = { fg = color }
    groups["SuperDtHeaderRainbow" .. idx] = { bg = hdr_bg, fg = color, bold = true }
  end

  local ed_pal = M.get_rainbow_palette(true)
  M.num_editor_rainbow = #ed_pal
  for idx, color in ipairs(ed_pal) do
    groups["SuperDtEditRainbow" .. idx] = { fg = color }
  end

  for name, spec in pairs(groups) do
    vim.api.nvim_set_hl(0, name, spec)
  end

  M._last_theme_sig = current_theme_sig()

  if not M._autocmd_registered then
    M._autocmd_registered = true
    local grp = vim.api.nvim_create_augroup("SuperDatatablesHighlights", { clear = true })
    vim.api.nvim_create_autocmd({ "ColorScheme", "UIEnter" }, {
      group = grp,
      callback = function()
        M.setup()
      end,
    })
    vim.api.nvim_create_autocmd("OptionSet", {
      group = grp,
      pattern = "background",
      callback = function()
        M.setup()
      end,
    })
  end
end

return M
