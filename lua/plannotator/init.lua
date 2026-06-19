--- plannotator.nvim — main entry point
--- Usage:
---   require("plannotator").setup({ ... })
local M = {}

local _setup_called = false

--- Setup the plugin.
--- Must be called once (typically from your init.lua / lazy.nvim config).
--- @param opts table|nil  See plannotator.config for available options
function M.setup(opts)
  if _setup_called then return end
  _setup_called = true

  -- 1. Merge user options
  local config = require("plannotator.config")
  config.setup(opts)

  -- 2. Suppress the browser so Neovim becomes the UI surface
  vim.env.PLANNOTATOR_SKIP_BROWSER_OPEN = "1"

  -- 3. Start the session-directory watcher
  local session_mod = require("plannotator.session")
  session_mod.start_watcher()
end

--- Return true if setup() has been called.
--- @return boolean
function M.is_setup()
  return _setup_called
end

--- Open (or connect to) a Plannotator session interactively.
--- If only one session is active, opens it immediately.
--- If multiple are active, prompts with vim.ui.select.
--- @param mode_filter? "plan"|"review"  Optionally filter by session mode
function M.open(mode_filter)
  if not _setup_called then
    vim.notify("plannotator.nvim: call setup() before using the plugin",
      vim.log.levels.ERROR, { title = "Plannotator" })
    return
  end

  local session_mod = require("plannotator.session")
  session_mod.pick_session(function(session)
    if not session then return end
    M.open_session(session)
  end, mode_filter)
end

--- Open a specific session directly.
--- @param session table  PlannotatorSession
function M.open_session(session)
  if session.mode == "plan" then
    require("plannotator.plan").open(session)
  elseif session.mode == "review" then
    require("plannotator.review").open(session)
  else
    vim.notify(
      "Unsupported session mode: " .. tostring(session.mode) ..
      " (supported: plan, review)",
      vim.log.levels.WARN, { title = "Plannotator" }
    )
  end
end

--- List active sessions and return them (useful for status bars etc.).
--- @return table[]
function M.list_sessions()
  return require("plannotator.session").list_sessions()
end

return M
