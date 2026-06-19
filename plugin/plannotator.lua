--- plannotator.nvim — auto-load entrypoint
--- Sourced automatically by Neovim when the plugin is on the runtimepath.
--- Registers the :Plannotator user command.
--- The watcher / env setup only activates after the user calls setup().

if vim.g.plannotator_loaded then return end
vim.g.plannotator_loaded = true

-- Require Neovim 0.10+ for vim.system()
if vim.fn.has("nvim-0.10") ~= 1 then
  vim.notify(
    "plannotator.nvim requires Neovim 0.10 or newer",
    vim.log.levels.ERROR,
    { title = "Plannotator" }
  )
  return
end

--- :Plannotator [plan|review]
---   With no argument: auto-detect session mode (prefers plan, then review).
---   With "plan":   only connect to plan-review sessions.
---   With "review": only connect to code-review sessions.
vim.api.nvim_create_user_command("Plannotator", function(cmd_opts)
  local plannotator = require("plannotator")

  if not plannotator.is_setup() then
    -- Auto-initialize with defaults if the user hasn't called setup() yet
    plannotator.setup()
  end

  local arg = cmd_opts.args ~= "" and cmd_opts.args or nil
  if arg and arg ~= "plan" and arg ~= "review" then
    vim.notify("Usage: :Plannotator [plan|review]", vim.log.levels.WARN, { title = "Plannotator" })
    return
  end

  plannotator.open(arg)
end, {
  nargs = "?",
  complete = function()
    return { "plan", "review" }
  end,
  desc = "Open a Plannotator plan/review session",
})
