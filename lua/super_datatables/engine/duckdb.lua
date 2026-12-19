-- Pure-Lua persistent in-memory DuckDB worker (vim.fn.jobstart + sentinel-framed JSON).
-- Zero external scripts, zero temp DB files, sub-5ms interactive query turnaround.

local config = require("super_datatables.config")

local M = {}

local active_sessions = {}
local version_cache = nil

local function get_bin()
  return (config.options and config.options.duckdb_bin) or "duckdb"
end

function M.is_available()
  return vim.fn.executable(get_bin()) == 1
end

function M.version()
  if version_cache ~= nil then
    return version_cache
  end
  if not M.is_available() then
    return nil
  end
  local res = vim.system({ get_bin(), "--version" }, { text = true }):wait()
  if res.code == 0 and res.stdout then
    version_cache = vim.trim(res.stdout)
  end
  return version_cache
end

function M.ensure_available()
  if M.is_available() then
    return true
  end
  vim.notify(
    "super-datatables: DuckDB CLI ('" .. get_bin() .. "') not found on $PATH.\n"
      .. "Install DuckDB for SQL, Parquet, UNNEST & multi-file folder analytics:\n"
      .. "  Arch:  sudo pacman -S duckdb\n"
      .. "  macOS: brew install duckdb\n"
      .. "  Linux: curl -fsSL https://github.com/duckdb/duckdb/releases/latest/download/duckdb-cli-linux-amd64.tar.gz | tar -xz -C ~/.local/bin",
    vim.log.levels.WARN
  )
  return false
end

function M.sql_str(s)
  return "'" .. tostring(s):gsub("'", "''") .. "'"
end

function M.sql_ident(name)
  return '"' .. tostring(name):gsub('"', '""') .. '"'
end

local Session = {}
Session.__index = Session

function M.new_session(opts)
  if not M.is_available() then
    return nil, "duckdb CLI binary not found on $PATH"
  end
  opts = opts or {}

  local self = setmetatable({
    job_id = nil,
    db_path = opts.db_path or ":memory:",
    seq = 0,
    queue = {},
    current = nil,
    stdout_buf = {},
    stderr_buf = {},
    partial_out = "",
    partial_err = "",
    closed = false,
    temp_files = {},
  }, Session)

  local ok, err = self:_spawn()
  if not ok then
    return nil, err
  end

  active_sessions[self] = true
  return self, nil
end

function Session:_spawn()
  local bin = get_bin()
  local job_id = vim.fn.jobstart({ bin, self.db_path }, {
    stdin = "pipe",
    stdout_buffered = false,
    stderr_buffered = false,
    on_stdout = function(_, data)
      if data then
        self:_on_stdout(data)
      end
    end,
    on_stderr = function(_, data)
      if data then
        self:_on_stderr(data)
      end
    end,
    on_exit = function(_, code)
      self.job_id = nil
      if self.current then
        local req = self.current
        self.current = nil
        local err_msg = vim.trim(table.concat(self.stderr_buf, "\n"))
        if err_msg == "" then
          err_msg = "DuckDB worker exited unexpectedly (code " .. tostring(code) .. ")"
        end
        vim.schedule(function()
          req.callback({ rows = nil, error = err_msg, elapsed_ms = 0 })
        end)
      end
      while #self.queue > 0 do
        local req = table.remove(self.queue, 1)
        vim.schedule(function()
          req.callback({ rows = nil, error = "DuckDB worker closed", elapsed_ms = 0 })
        end)
      end
    end,
  })

  if not job_id or job_id <= 0 then
    return false, "Failed to start DuckDB worker process"
  end

  self.job_id = job_id
  vim.fn.chansend(self.job_id, ".mode json\n.nullvalue null\n")
  return true, nil
end

function Session:_on_stderr(data)
  for idx, chunk in ipairs(data) do
    if idx == 1 then
      self.partial_err = self.partial_err .. chunk
    else
      if self.partial_err ~= "" then
        self.stderr_buf[#self.stderr_buf + 1] = self.partial_err
      end
      self.partial_err = chunk
    end
  end
end

function Session:_on_stdout(data)
  for idx, chunk in ipairs(data) do
    local line
    if idx == 1 then
      self.partial_out = self.partial_out .. chunk
      if #data == 1 then
        return
      end
      line = self.partial_out
      self.partial_out = ""
    elseif idx == #data then
      self.partial_out = chunk
      return
    else
      line = chunk
    end

    line = line:gsub("\r$", "")
    if self.current and line == self.current.sentinel then
      local has_out = #self.stdout_buf > 0
      local has_err = #self.stderr_buf > 0 or self.partial_err ~= ""
      if has_out or has_err then
        self:_finish_current()
      else
        local expected_req = self.current
        vim.defer_fn(function()
          if self.current == expected_req then
            self:_finish_current()
          end
        end, 15)
      end
    else
      self.stdout_buf[#self.stdout_buf + 1] = line
    end
  end
end

function Session:_finish_current()
  local req = self.current
  self.current = nil

  local raw_out = vim.trim(table.concat(self.stdout_buf, "\n"))
  if self.partial_err ~= "" then
    self.stderr_buf[#self.stderr_buf + 1] = self.partial_err
    self.partial_err = ""
  end
  local raw_err = vim.trim(table.concat(self.stderr_buf, "\n"))
  self.stdout_buf = {}
  self.stderr_buf = {}

  local elapsed_ms = (vim.uv.hrtime() - req.start_ns) / 1e6

  local result
  if raw_err ~= "" and raw_out == "" then
    result = { rows = nil, error = raw_err, elapsed_ms = elapsed_ms }
  elseif raw_out == "" then
    result = { rows = {}, error = (raw_err ~= "" and raw_err or nil), elapsed_ms = elapsed_ms }
  else
    local ok, decoded = pcall(vim.json.decode, raw_out, { luanil = { object = false, array = false } })
    if ok and type(decoded) == "table" then
      result = { rows = decoded, error = nil, elapsed_ms = elapsed_ms, raw = raw_out }
    else
      local last_arr = raw_out:match("(%[.*%])$")
      if last_arr then
        local ok2, decoded2 = pcall(vim.json.decode, last_arr, { luanil = { object = false, array = false } })
        if ok2 and type(decoded2) == "table" then
          result = { rows = decoded2, error = nil, elapsed_ms = elapsed_ms, raw = last_arr }
        end
      end
      if not result then
        result = {
          rows = nil,
          error = raw_err ~= "" and raw_err or ("Failed to decode DuckDB JSON output: " .. raw_out:sub(1, 200)),
          elapsed_ms = elapsed_ms,
        }
      end
    end
  end

  vim.schedule(function()
    req.callback(result)
  end)

  self:_pump()
end

function Session:_pump()
  if self.current or #self.queue == 0 or self.closed then
    return
  end
  if not self.job_id then
    local ok, err = self:_spawn()
    if not ok then
      local req = table.remove(self.queue, 1)
      vim.schedule(function()
        req.callback({ rows = nil, error = err, elapsed_ms = 0 })
      end)
      return
    end
  end

  local req = table.remove(self.queue, 1)
  self.current = req
  self.stdout_buf = {}
  self.stderr_buf = {}
  self.partial_out = ""
  self.partial_err = ""
  req.start_ns = vim.uv.hrtime()

  local sql = vim.trim(req.sql)
  if sql ~= "" and sql:sub(-1) ~= ";" then
    sql = sql .. ";"
  end

  vim.fn.chansend(self.job_id, sql .. "\n.print " .. req.sentinel .. "\n")
end

function Session:query(sql, callback)
  if self.closed then
    vim.schedule(function()
      callback({ rows = nil, error = "DuckDB session is closed", elapsed_ms = 0 })
    end)
    return
  end
  self.seq = self.seq + 1
  local sentinel = string.format("__SUPER_DT_END_%d_%d__", self.seq, math.random(10000, 99999))
  self.queue[#self.queue + 1] = {
    sql = sql,
    sentinel = sentinel,
    callback = callback,
    start_ns = 0,
  }
  self:_pump()
end

function Session:query_sync(sql, timeout_ms)
  local done = false
  local out = nil
  self:query(sql, function(res)
    out = res
    done = true
  end)
  local ok = vim.wait(timeout_ms or 10000, function()
    return done
  end, 5)
  if not ok then
    return { rows = nil, error = "DuckDB query timed out after " .. tostring(timeout_ms or 10000) .. "ms", elapsed_ms = timeout_ms or 10000 }
  end
  return out
end

function Session:register_temp_file(path)
  if path and path ~= "" then
    self.temp_files[#self.temp_files + 1] = path
  end
end

function Session:close()
  if self.closed then
    return
  end
  self.closed = true
  active_sessions[self] = nil
  if self.job_id then
    pcall(vim.fn.chansend, self.job_id, ".quit\n")
    pcall(vim.fn.jobstop, self.job_id)
    self.job_id = nil
  end
  for _, f in ipairs(self.temp_files) do
    pcall(os.remove, f)
  end
  self.temp_files = {}
end

function M.close_all()
  for sess in pairs(active_sessions) do
    pcall(function()
      sess:close()
    end)
  end
end

local grp = vim.api.nvim_create_augroup("SuperDatatablesDuckDbCleanup", { clear = true })
vim.api.nvim_create_autocmd("VimLeavePre", {
  group = grp,
  callback = M.close_all,
})

return M
