--- plannotator.nvim — plan review UI
--- Opens a read-only markdown buffer (left) + feedback panel (right).
local M = {}

local http        = require("plannotator.http")
local annotations = require("plannotator.annotations")
local config      = require("plannotator.config")
local util        = require("plannotator.util")

-- ─── State ────────────────────────────────────────────────────────────────────

--- Active plan sessions keyed by session URL.
--- @type table<string, { plan_buf: number, feedback_buf: number, session: table }>
local _active = {}

-- ─── Helpers ──────────────────────────────────────────────────────────────────

--- Read the feedback buffer, stripping lines that start with "--".
--- @param feedback_buf number
--- @return string
local function collect_feedback(feedback_buf)
  if not vim.api.nvim_buf_is_valid(feedback_buf) then return "" end
  local lines = vim.api.nvim_buf_get_lines(feedback_buf, 0, -1, false)
  local kept = {}
  for _, line in ipairs(lines) do
    if not line:match("^%s*%-%-") then
      table.insert(kept, line)
    end
  end
  -- Trim trailing empty lines
  while #kept > 0 and kept[#kept]:match("^%s*$") do table.remove(kept) end
  return table.concat(kept, "\n")
end

--- Set buffer-local keymaps for a plan review buffer.
--- @param bufnr      number
--- @param session    table   Session info
--- @param is_plan    boolean  true = plan buffer (visual annotations enabled)
local function set_keymaps(bufnr, session, is_plan)
  local km = config.options.keymaps
  local url = session.url

  local opts = { buffer = bufnr, silent = true, noremap = true }

  -- Approve
  vim.keymap.set("n", km.approve, function() M.approve(session) end, opts)
  -- Deny / send feedback
  vim.keymap.set("n", km.deny, function() M.deny(session) end, opts)
  -- Quit / close
  vim.keymap.set("n", km.quit, function() M.close(session) end, opts)
  -- List annotations
  vim.keymap.set("n", km.list_annotations, function()
    annotations.list_annotations(url)
  end, opts)

  if is_plan then
    -- Visual-mode annotation keymaps (plan buffer)
    vim.keymap.set("x", km.comment, function()
      local s = vim.fn.line("v")
      local e = vim.fn.line(".")
      if s > e then s, e = e, s end
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "n", false)
      vim.schedule(function()
        annotations.add_comment(bufnr, url, nil, nil, s, e)
      end)
    end, opts)

    vim.keymap.set("x", km.suggestion, function()
      local s = vim.fn.line("v")
      local e = vim.fn.line(".")
      if s > e then s, e = e, s end
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "n", false)
      vim.schedule(function()
        annotations.add_suggestion(bufnr, url, nil, nil, s, e)
      end)
    end, opts)

    vim.keymap.set("x", km.delete, function()
      local s = vim.fn.line("v")
      local e = vim.fn.line(".")
      if s > e then s, e = e, s end
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "n", false)
      vim.schedule(function()
        annotations.add_deletion(bufnr, url, nil, nil, s, e)
      end)
    end, opts)
  end
end

--- Update the winbar status line for the plan buffer window.
--- @param win number
--- @param session_url string
local function update_winbar(win, session_url)
  if not vim.api.nvim_win_is_valid(win) then return end
  local count = annotations.count(session_url)
  local km = config.options.keymaps
  local annotation_info = count > 0
    and ("%d annotation%s  "):format(count, count == 1 and "" or "s")
    or "No annotations  "
  vim.wo[win].winbar = " Plannotator: Plan Review  " ..
    annotation_info ..
    km.approve .. " approve  " ..
    km.deny .. " deny  " ..
    km.quit .. " close"
end

-- ─── Public API ───────────────────────────────────────────────────────────────

--- Open the plan review UI for a session.
--- @param session table  PlannotatorSession
function M.open(session)
  -- If already open for this session, just switch to it
  if _active[session.url] then
    local state = _active[session.url]
    if vim.api.nvim_buf_is_valid(state.plan_buf) then
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_get_buf(win) == state.plan_buf then
          vim.api.nvim_set_current_win(win)
          return
        end
      end
    end
  end

  http.get(session.url, "/api/plan", function(err, data)
    if err then
      vim.notify("Failed to load plan: " .. err, vim.log.levels.ERROR, { title = "Plannotator" })
      return
    end

    local plan_text = data.plan or ""
    local version_info = data.versionInfo
    local title = " Plan Review"
    if version_info then
      title = title .. string.format(" (v%d/%d, %s)",
        version_info.version, version_info.totalVersions, version_info.project)
    end

    -- Open a new tab for the review session
    vim.cmd("tabnew")

    -- ── Left: Plan buffer (read-only markdown) ────────────────────────────
    local plan_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_name(plan_buf, "plannotator://plan/" .. session.url)
    vim.api.nvim_buf_set_lines(plan_buf, 0, -1, false, vim.split(plan_text, "\n"))
    vim.bo[plan_buf].filetype    = "markdown"
    vim.bo[plan_buf].modifiable  = false
    vim.bo[plan_buf].buftype     = "nofile"
    vim.bo[plan_buf].bufhidden   = "wipe"
    vim.bo[plan_buf].swapfile    = false
    vim.b[plan_buf].plannotator_session_url = session.url

    local plan_win = vim.api.nvim_get_current_win()
    vim.wo[plan_win].number         = true
    vim.wo[plan_win].relativenumber = false
    vim.wo[plan_win].wrap           = true
    vim.wo[plan_win].linebreak      = true
    vim.wo[plan_win].foldmethod     = "manual"

    -- ── Right: Feedback buffer ────────────────────────────────────────────
    vim.cmd("vsplit")
    local feedback_win = vim.api.nvim_get_current_win()
    local feedback_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_win_set_buf(feedback_win, feedback_buf)
    vim.api.nvim_buf_set_name(feedback_buf, "plannotator://feedback/" .. session.url)

    local feedback_lines = {
      "-- Write your feedback below.",
      "-- Lines starting with -- are ignored.",
      "-- Press " .. config.options.keymaps.approve .. " to approve, " .. config.options.keymaps.deny .. " to deny.",
      "",
    }
    vim.api.nvim_buf_set_lines(feedback_buf, 0, -1, false, feedback_lines)
    vim.bo[feedback_buf].filetype  = "markdown"
    vim.bo[feedback_buf].buftype   = "nofile"
    vim.bo[feedback_buf].bufhidden = "wipe"
    vim.bo[feedback_buf].swapfile  = false
    vim.b[feedback_buf].plannotator_session_url = session.url

    vim.wo[feedback_win].number         = true
    vim.wo[feedback_win].relativenumber = false
    vim.wo[feedback_win].wrap           = true
    vim.wo[feedback_win].linebreak      = true

    -- Resize: plan takes ~65% of width
    local total_width = vim.o.columns
    vim.api.nvim_win_set_width(plan_win, math.floor(total_width * 0.65))

    -- Winbar on plan window
    update_winbar(plan_win, session.url)
    vim.wo[feedback_win].winbar = title

    -- Set title via autocmd on the plan window
    -- Set keymaps
    set_keymaps(plan_buf, session, true)
    set_keymaps(feedback_buf, session, false)

    -- Store state
    _active[session.url] = {
      plan_buf     = plan_buf,
      feedback_buf = feedback_buf,
      plan_win     = plan_win,
      feedback_win = feedback_win,
      session      = session,
    }

    -- Move cursor to plan window, top of file
    vim.api.nvim_set_current_win(plan_win)
    vim.api.nvim_win_set_cursor(plan_win, { 1, 0 })

    -- Autocmd: clean up state when tab/buffers are closed
    vim.api.nvim_create_autocmd({ "BufWipeout" }, {
      buffer = plan_buf,
      once = true,
      callback = function()
        annotations.clear(session.url)
        _active[session.url] = nil
      end,
    })
  end)
end

--- Approve the plan (POST /api/approve).
--- @param session table
function M.approve(session)
  local state = _active[session.url]
  local global_fb = state and collect_feedback(state.feedback_buf) or ""
  local feedback = annotations.format_feedback(session.url, global_fb)

  local body = {}
  if feedback ~= "" then body.feedback = feedback end

  http.post(session.url, "/api/approve", body, function(err, _data)
    if err then
      vim.notify("Approve failed: " .. err, vim.log.levels.ERROR, { title = "Plannotator" })
      return
    end
    vim.notify("Plan approved", vim.log.levels.INFO, { title = "Plannotator" })
    M.close(session)
  end)
end

--- Deny the plan and send feedback (POST /api/deny).
--- @param session table
function M.deny(session)
  local state = _active[session.url]
  local global_fb = state and collect_feedback(state.feedback_buf) or ""
  local feedback = annotations.format_feedback(session.url, global_fb)

  if feedback == "" then
    vim.notify("Please add feedback before denying (use the right panel or add annotations).",
      vim.log.levels.WARN, { title = "Plannotator" })
    return
  end

  http.post(session.url, "/api/deny", { feedback = feedback }, function(err, _data)
    if err then
      vim.notify("Deny failed: " .. err, vim.log.levels.ERROR, { title = "Plannotator" })
      return
    end
    vim.notify("Plan denied — feedback sent to agent", vim.log.levels.INFO, { title = "Plannotator" })
    M.close(session)
  end)
end

--- Close the plan review tab/buffers without sending anything.
--- @param session table
function M.close(session)
  annotations.clear(session.url)
  _active[session.url] = nil
  util.close_tab()
end

return M
