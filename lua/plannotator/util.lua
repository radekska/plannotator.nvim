--- plannotator.nvim — utility helpers
local M = {}

--- Read a file and return its contents, or nil on error
--- @param path string
--- @return string|nil
function M.read_file(path)
  local ok, data = pcall(vim.fn.readfile, path)
  if not ok or type(data) ~= "table" then return nil end
  return table.concat(data, "\n")
end

--- Read a JSON file and return the decoded table, or nil on error
--- @param path string
--- @return table|nil
function M.read_json(path)
  local raw = M.read_file(path)
  if not raw or raw == "" then return nil end
  local ok, decoded = pcall(vim.json.decode, raw)
  if not ok then return nil end
  return decoded
end

--- Resolve the plannotator data directory.
--- Respects config.data_dir, then PLANNOTATOR_DATA_DIR env, then ~/.plannotator
--- @return string
function M.data_dir()
  local cfg = require("plannotator.config").options
  if cfg.data_dir and cfg.data_dir ~= "" then
    return vim.fn.expand(cfg.data_dir)
  end
  local env = vim.env.PLANNOTATOR_DATA_DIR
  if env and env ~= "" then
    return vim.fn.expand(env)
  end
  return vim.fn.expand("~/.plannotator")
end

--- Check whether a PID is alive (POSIX: kill -0)
--- @param pid number|string
--- @return boolean
function M.is_pid_alive(pid)
  if not pid then return false end
  -- vim.fn.system is synchronous — fine for a quick signal-0 check
  vim.fn.system("kill -0 " .. tostring(pid) .. " 2>/dev/null")
  return vim.v.shell_error == 0
end

--- Parse a unified diff and return a list of changed files with stats.
--- @param raw_patch string  Unified diff text
--- @return table  List of { path, old_path, status, added, removed } tables
function M.parse_diff_files(raw_patch)
  local files = {}
  local current = nil

  for line in (raw_patch .. "\n"):gmatch("([^\n]*)\n") do
    -- New file header: diff --git a/X b/Y
    local a_path, b_path = line:match("^diff %-%-git a/(.*) b/(.*)")
    if a_path then
      if current then table.insert(files, current) end
      current = {
        path     = b_path,
        old_path = a_path,
        status   = "M", -- modified by default; overridden below
        added    = 0,
        removed  = 0,
      }
    elseif current then
      if line:match("^new file") then
        current.status = "A"
      elseif line:match("^deleted file") then
        current.status = "D"
      elseif line:match("^rename") then
        current.status = "R"
      elseif line:match("^%+%+%+ ") or line:match("^%-%-%-") then
        -- skip header lines
      elseif line:match("^%+") and not line:match("^%+%+%+") then
        current.added = current.added + 1
      elseif line:match("^%-") and not line:match("^%-%-%-") then
        current.removed = current.removed + 1
      end
    end
  end

  if current then table.insert(files, current) end
  return files
end

--- Create a debounced version of fn that fires ms milliseconds after the last call.
--- @param fn function
--- @param ms number  Milliseconds to wait
--- @return function
function M.debounce(fn, ms)
  local timer = vim.uv.new_timer()
  return function(...)
    local args = { ... }
    timer:stop()
    timer:start(ms, 0, vim.schedule_wrap(function()
      fn(unpack(args))
    end))
  end
end

--- Close all plannotator buffers in the current tab and then close the tab.
--- Falls back to just wiping the buffers if there's only one tab.
function M.close_tab()
  -- Collect plannotator buffer numbers in this tab
  local bufs_to_wipe = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local buf = vim.api.nvim_win_get_buf(win)
    local name = vim.api.nvim_buf_get_name(buf)
    if name:match("^plannotator://") then
      table.insert(bufs_to_wipe, buf)
    end
  end

  local tabs = vim.api.nvim_list_tabpages()
  if #tabs > 1 then
    vim.cmd("tabclose")
  else
    -- Single tab: just wipe the plannotator buffers
    for _, buf in ipairs(bufs_to_wipe) do
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end
end

--- Format a file stat line for the file-list buffer.
--- @param file table  { path, status, added, removed }
--- @return string
function M.format_file_stat(file)
  local status_icon = ({ A = "", D = "", R = "󰁔", M = "" })[file.status] or ""
  local stats = ""
  if file.added > 0 and file.removed > 0 then
    stats = string.format("+%d -%d", file.added, file.removed)
  elseif file.added > 0 then
    stats = string.format("+%d", file.added)
  elseif file.removed > 0 then
    stats = string.format("-%d", file.removed)
  end
  return string.format("%s %s  %s", status_icon, file.path, stats)
end

--- URL-encode a string (encode path separators too for query params)
--- @param s string
--- @return string
function M.url_encode(s)
  return s:gsub("[^%w%-._~]", function(c)
    return string.format("%%%02X", string.byte(c))
  end)
end

return M
