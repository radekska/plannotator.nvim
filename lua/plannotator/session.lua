--- plannotator.nvim — session registry discovery and file watcher
local M = {}

local util = require("plannotator.util")
local config = require("plannotator.config")

--- Active fs_event handle (or nil when not watching)
local _watcher = nil

--- Set of PIDs we have already notified about (to avoid duplicate notifications)
local _notified = {}

--- @class PlannotatorSession
--- @field pid    number
--- @field port   number
--- @field url    string   Full base URL, e.g. "http://localhost:12345"
--- @field mode   "plan"|"review"|"annotate"|"archive"|"goal-setup"
--- @field project string
--- @field startedAt string  ISO timestamp
--- @field label  string

--- Resolve the sessions directory path.
--- @return string
function M.sessions_dir()
  return util.data_dir() .. "/sessions"
end

--- Read and parse all session JSON files, filtering out dead PIDs.
--- Returns sessions sorted newest-first.
--- @return PlannotatorSession[]
function M.list_sessions()
  local dir = M.sessions_dir()
  local entries = vim.fn.glob(dir .. "/*.json", false, true)
  if type(entries) ~= "table" then return {} end

  local sessions = {}
  for _, path in ipairs(entries) do
    local data = util.read_json(path)
    if data and data.pid and data.url and data.mode then
      if util.is_pid_alive(data.pid) then
        table.insert(sessions, data)
      else
        -- Stale — clean up silently
        pcall(vim.fn.delete, path)
      end
    end
  end

  -- Sort newest first
  table.sort(sessions, function(a, b)
    return (a.startedAt or "") > (b.startedAt or "")
  end)

  return sessions
end

--- Show a notification (respects config.notify).
--- @param msg   string
--- @param level number  vim.log.levels.*
local function notify(msg, level)
  if config.options.notify then
    vim.notify(msg, level, { title = "Plannotator" })
  end
end

--- Scan for sessions that are new since the last scan and notify.
local function scan_and_notify()
  local sessions = M.list_sessions()
  for _, session in ipairs(sessions) do
    local key = tostring(session.pid)
    if not _notified[key] then
      _notified[key] = true
      local mode_label = session.mode == "plan" and "Plan review" or "Code review"
      local project = session.project ~= "" and (" (" .. session.project .. ")") or ""
      notify(
        mode_label .. " ready" .. project .. " — press " ..
        (config.options.keymaps and config.options.keymaps.open or "<leader>pp") ..
        " or :Plannotator to open",
        vim.log.levels.INFO
      )
    end
  end

  -- Prune notified set: remove PIDs that are no longer alive
  local alive_pids = {}
  for _, s in ipairs(sessions) do alive_pids[tostring(s.pid)] = true end
  for pid in pairs(_notified) do
    if not alive_pids[pid] then _notified[pid] = nil end
  end
end

--- Start watching the sessions directory for new session files.
--- Safe to call multiple times — only one watcher is active at a time.
function M.start_watcher()
  if _watcher then return end

  local dir = M.sessions_dir()
  -- Ensure the directory exists so the watcher can attach
  vim.fn.mkdir(dir, "p")

  local debounced_scan = util.debounce(scan_and_notify, 300)

  local handle = vim.uv.new_fs_event()
  if not handle then return end

  local ok, err = handle:start(dir, {}, function(fs_err, _filename, _events)
    if fs_err then return end
    debounced_scan()
  end)

  if not ok then
    notify("Failed to watch sessions dir: " .. tostring(err), vim.log.levels.WARN)
    return
  end

  _watcher = handle

  -- Do an initial scan in case a session already exists when setup() is called
  vim.schedule(scan_and_notify)
end

--- Stop the sessions directory watcher.
function M.stop_watcher()
  if _watcher then
    pcall(function() _watcher:stop() end)
    pcall(function() _watcher:close() end)
    _watcher = nil
  end
end

--- Interactively pick a Plannotator session (or auto-select if only one).
--- Calls callback(session) with the chosen session, or callback(nil) on cancel/none.
--- @param callback fun(session: PlannotatorSession|nil)
--- @param mode_filter? "plan"|"review"  Optional: filter by mode
function M.pick_session(callback, mode_filter)
  local sessions = M.list_sessions()

  -- Filter by mode if requested
  if mode_filter then
    local filtered = {}
    for _, s in ipairs(sessions) do
      if s.mode == mode_filter then table.insert(filtered, s) end
    end
    sessions = filtered
  end

  if #sessions == 0 then
    notify("No active Plannotator sessions found", vim.log.levels.WARN)
    callback(nil)
    return
  end

  if #sessions == 1 then
    callback(sessions[1])
    return
  end

  -- Multiple sessions — let user pick
  vim.ui.select(sessions, {
    prompt = "Select Plannotator session:",
    format_item = function(s)
      local mode_label = s.mode == "plan" and "[plan]" or "[review]"
      local project = s.project ~= "" and s.project or "unknown"
      return string.format("%s %s — %s", mode_label, project, s.label or s.url)
    end,
  }, function(choice)
    callback(choice)
  end)
end

return M
