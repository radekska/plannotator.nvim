--- plannotator.nvim — configuration module
local M = {}

M.defaults = {
  -- Override the plannotator data directory (default: ~/.plannotator)
  -- Equivalent to the PLANNOTATOR_DATA_DIR environment variable
  data_dir = nil,

  -- Notification settings
  notify = true,

  -- Buffer-local keymaps applied during plan/review sessions
  keymaps = {
    open             = "<leader>pp", -- Open / connect to a Plannotator session
    approve          = "<leader>pa", -- Approve plan or code review
    deny             = "<leader>pd", -- Deny plan / send feedback
    comment          = "gc",         -- (visual) Add comment to selected lines
    suggestion       = "gs",         -- (visual) Add code suggestion to selected lines
    delete           = "gd",         -- (visual) Mark selected lines for deletion
    list_annotations = "ga",         -- List all annotations in floating window
    quit             = "q",          -- Close review buffers / tab
  },
}

--- Resolved options (set after setup())
M.options = {}

--- Deep-merge src into dst (dst wins on scalar conflicts)
--- @param dst table
--- @param src table
--- @return table
local function deep_merge(dst, src)
  for k, v in pairs(src) do
    if type(v) == "table" and type(dst[k]) == "table" then
      deep_merge(dst[k], v)
    elseif dst[k] == nil then
      dst[k] = v
    end
  end
  return dst
end

--- Initialize config with user options
--- @param opts table|nil
function M.setup(opts)
  M.options = deep_merge(vim.deepcopy(opts or {}), M.defaults)
end

return M
