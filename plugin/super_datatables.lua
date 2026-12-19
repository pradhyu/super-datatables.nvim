if vim.g.loaded_super_datatables then
  return
end
vim.g.loaded_super_datatables = true

local SUBCOMMANDS = {
  "hub",
  "open",
  "table",
  "dir",
  "glob",
  "sql",
  "profile",
  "preview",
  "copy",
  "export",
  "save",
  "rainbow",
  "zebra",
  "heatmap",
  "border",
  "help",
  "reload",
}

local function ensure_init()
  local dt = require("super_datatables")
  if not dt._initialized then
    dt.setup()
  end
  return dt
end

local function dispatch(cmd)
  local dt = ensure_init()
  local args = cmd.fargs
  local sub = args[1] or "open"
  local rest = table.concat(vim.list_slice(args, 2), " ")

  if sub == "hub" then
    dt.hub()
  elseif sub == "open" or sub == "table" or sub == "csv" or sub == "view" then
    dt.open(rest ~= "" and rest or nil)
  elseif sub == "dir" or sub == "glob" or sub == "folder" then
    dt.dir(args[2], args[3])
  elseif sub == "sql" or sub == "duckdb" then
    dt.sql(rest ~= "" and rest or nil)
  elseif sub == "profile" or sub == "summarize" then
    dt.profile()
  elseif sub == "preview" or sub == "markdown" or sub == "ascii" then
    local style = (sub == "markdown" or sub == "ascii") and sub or (args[2] or "markdown")
    dt.preview(style)
  elseif sub == "copy" or sub == "yank" then
    dt.copy(args[2] or "markdown")
  elseif sub == "export" then
    dt.export(args[2] or "csv", args[3])
  elseif sub == "save" then
    dt.save(rest ~= "" and rest or nil)
  elseif sub == "rainbow" then
    dt.toggle_rainbow()
  elseif sub == "zebra" or sub == "zebra_rows" then
    dt.toggle_zebra_rows()
  elseif sub == "heatmap" then
    dt.toggle_heatmap()
  elseif sub == "border" then
    dt.cycle_border_style()
  elseif sub == "help" then
    dt.help(args[2])
  elseif sub == "reload" then
    dt.reload()
  else
    vim.notify("super-datatables: Unknown subcommand '" .. sub .. "'. Try :SuperData hub", vim.log.levels.WARN)
  end
end

local function complete(arglead, cmdline)
  local parts = vim.split(cmdline, "%s+", { trimempty = true })
  if #parts <= 2 then
    return vim.tbl_filter(function(item)
      return item:find("^" .. vim.pesc(arglead)) ~= nil
    end, SUBCOMMANDS)
  end
  if parts[2] == "open" or parts[2] == "table" or parts[2] == "dir" or parts[2] == "glob" or parts[2] == "save" then
    return vim.fn.getcompletion(arglead, "file")
  end
  if parts[2] == "export" and #parts == 3 then
    return { "csv", "parquet", "json", "jsonl" }
  end
  if (parts[2] == "preview" or parts[2] == "copy") and #parts == 3 then
    return { "markdown", "ascii", "unicode", "rounded", "grid", "simple" }
  end
  if parts[2] == "help" and #parts == 3 then
    return { "table", "sql", "autofilter", "editor", "global" }
  end
  return {}
end

vim.api.nvim_create_user_command("SuperData", dispatch, {
  nargs = "*",
  desc = "SuperDatatables Unified 2D Grid & Analytics",
  complete = complete,
})

vim.api.nvim_create_user_command("SuperDatatables", dispatch, {
  nargs = "*",
  desc = "SuperDatatables Unified 2D Grid & Analytics",
  complete = complete,
})

vim.api.nvim_create_user_command("SuperDatatablesReload", function()
  require("super_datatables").reload()
end, { desc = "Hot-reload super-datatables.nvim" })
