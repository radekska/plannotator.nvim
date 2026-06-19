--- plannotator.nvim — code review UI
--- File list buffer (left) + per-file native diffthis (center + right).
local M = {}

local http        = require("plannotator.http")
local annotations = require("plannotator.annotations")
local config      = require("plannotator.config")
local util        = require("plannotator.util")

-- ─── State ────────────────────────────────────────────────────────────────────

--- @class ReviewState
--- @field session       table          PlannotatorSession
--- @field files         table[]        Parsed file list from diff
--- @field list_buf      number         File list buffer
--- @field list_win      number         File list window
--- @field old_buf       number|nil     Current old-content buffer
--- @field new_buf       number|nil     Current new-content buffer
--- @field old_win       number|nil     Current old-content window
--- @field new_win       number|nil     Current new-content window
--- @field current_file  table|nil      Currently displayed file entry

--- Active review sessions keyed by session URL.
--- @type table<string, ReviewState>
local _active = {}

-- ─── Highlight groups ─────────────────────────────────────────────────────────

local function setup_highlights()
  vim.api.nvim_set_hl(0, "PlannotatorFileAdded",    { fg = "#98c379", bold = true, default = true })
  vim.api.nvim_set_hl(0, "PlannotatorFileDeleted",  { fg = "#e06c75", bold = true, default = true })
  vim.api.nvim_set_hl(0, "PlannotatorFileModified", { fg = "#e5c07b", bold = true, default = true })
  vim.api.nvim_set_hl(0, "PlannotatorFileRenamed",  { fg = "#61afef", bold = true, default = true })
  vim.api.nvim_set_hl(0, "PlannotatorFileStat",     { fg = "#abb2bf", default = true })
  vim.api.nvim_set_hl(0, "PlannotatorSelected",     { bg = "#3e4452", bold = true, default = true })
end

-- ─── File list buffer ─────────────────────────────────────────────────────────

--- Render the file list buffer content for a review state.
--- @param state ReviewState
local function render_file_list(state)
  local buf = state.list_buf
  if not vim.api.nvim_buf_is_valid(buf) then return end

  vim.bo[buf].modifiable = true
  local lines = {}
  local highlights = {} -- { line (0-indexed), col_start, col_end, hl_group }

  table.insert(lines, " Changed files (" .. #state.files .. ")")
  table.insert(lines, "")

  for i, file in ipairs(state.files) do
    local is_current = state.current_file and state.current_file.path == file.path
    local status_icon = ({ A = " ", D = " ", R = "󰁔 ", M = " " })[file.status] or "  "
    local hl = ({
      A = "PlannotatorFileAdded",
      D = "PlannotatorFileDeleted",
      R = "PlannotatorFileRenamed",
      M = "PlannotatorFileModified",
    })[file.status] or "PlannotatorFileModified"

    local prefix = is_current and "▶ " or "  "
    local stat_str = ""
    if file.added > 0 then stat_str = stat_str .. "+" .. file.added .. " " end
    if file.removed > 0 then stat_str = stat_str .. "-" .. file.removed end

    local line = prefix .. status_icon .. file.path
    local stat_col = #line
    if stat_str ~= "" then line = line .. "  " .. stat_str end

    table.insert(lines, line)

    local line_idx = #lines - 1 -- 0-indexed
    -- Highlight status icon
    table.insert(highlights, { line_idx, 2, 2 + #status_icon, hl })
    -- Highlight stat string
    if stat_str ~= "" then
      table.insert(highlights, { line_idx, stat_col + 2, #line, "PlannotatorFileStat" })
    end
    -- Highlight whole line if selected
    if is_current then
      table.insert(highlights, { line_idx, 0, #line, "PlannotatorSelected" })
    end

    -- Store file index on the line for navigation
    state.files[i]._line = #lines -- 1-indexed
  end

  table.insert(lines, "")
  table.insert(lines, "  <CR> open · " ..
    config.options.keymaps.approve .. " approve · " ..
    config.options.keymaps.deny .. " send feedback · " ..
    config.options.keymaps.quit .. " close")

  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  -- Apply highlights
  local ns = vim.api.nvim_create_namespace("plannotator_filelist")
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, h in ipairs(highlights) do
    local line_idx, col_s, col_e, hl_group = h[1], h[2], h[3], h[4]
    pcall(vim.api.nvim_buf_add_highlight, buf, ns, hl_group, line_idx, col_s, col_e)
  end
end

--- Return the file entry for the cursor line in the list buffer, or nil.
--- @param state ReviewState
--- @return table|nil
local function file_at_cursor(state)
  local cursor_line = vim.api.nvim_win_get_cursor(state.list_win)[1] -- 1-indexed
  for _, file in ipairs(state.files) do
    if file._line == cursor_line then return file end
  end
  return nil
end

-- ─── Diff buffers ─────────────────────────────────────────────────────────────

--- Close currently open diff windows/buffers (without closing the list).
--- @param state ReviewState
local function close_diff_windows(state)
  if state.old_win and vim.api.nvim_win_is_valid(state.old_win) then
    pcall(vim.api.nvim_win_close, state.old_win, true)
  end
  if state.new_win and vim.api.nvim_win_is_valid(state.new_win) then
    pcall(vim.api.nvim_win_close, state.new_win, true)
  end
  if state.old_buf and vim.api.nvim_buf_is_valid(state.old_buf) then
    pcall(vim.api.nvim_buf_delete, state.old_buf, { force = true })
  end
  if state.new_buf and vim.api.nvim_buf_is_valid(state.new_buf) then
    pcall(vim.api.nvim_buf_delete, state.new_buf, { force = true })
  end
  state.old_win, state.new_win = nil, nil
  state.old_buf, state.new_buf = nil, nil
end

--- Detect filetype from file extension.
--- @param path string
--- @return string
local function ft_from_path(path)
  local ext = path:match("%.([^%.]+)$")
  if not ext then return "text" end
  local map = {
    ts = "typescript", tsx = "typescriptreact",
    js = "javascript", jsx = "javascriptreact",
    lua = "lua", py = "python", rb = "ruby",
    go = "go", rs = "rust", c = "c", cpp = "cpp",
    h = "c", hpp = "cpp", cs = "cs", java = "java",
    sh = "sh", bash = "sh", zsh = "sh",
    md = "markdown", mdx = "markdown",
    json = "json", yaml = "yaml", yml = "yaml",
    toml = "toml", html = "html", css = "css",
    scss = "scss", sql = "sql", vim = "vim",
  }
  return map[ext:lower()] or "text"
end

--- Set buffer-local keymaps for a diff content buffer.
--- @param bufnr  number
--- @param state  ReviewState
--- @param side   "old"|"new"
local function set_diff_keymaps(bufnr, state, side)
  local km = config.options.keymaps
  local url = state.session.url
  local file = state.current_file
  local opts = { buffer = bufnr, silent = true, noremap = true }

  vim.keymap.set("n", km.approve, function() M.approve(state.session) end, opts)
  vim.keymap.set("n", km.deny,    function() M.deny(state.session) end, opts)
  vim.keymap.set("n", km.quit,    function() M.close(state.session) end, opts)
  vim.keymap.set("n", km.list_annotations, function()
    annotations.list_annotations(url)
  end, opts)

  -- Visual-mode annotation keymaps
  vim.keymap.set("x", km.comment, function()
    local s = vim.fn.line("v")
    local e = vim.fn.line(".")
    if s > e then s, e = e, s end
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "n", false)
    vim.schedule(function()
      annotations.add_comment(bufnr, url, file and file.path or nil, side, s, e)
    end)
  end, opts)

  vim.keymap.set("x", km.suggestion, function()
    local s = vim.fn.line("v")
    local e = vim.fn.line(".")
    if s > e then s, e = e, s end
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "n", false)
    vim.schedule(function()
      annotations.add_suggestion(bufnr, url, file and file.path or nil, side, s, e)
    end)
  end, opts)

  vim.keymap.set("x", km.delete, function()
    local s = vim.fn.line("v")
    local e = vim.fn.line(".")
    if s > e then s, e = e, s end
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "n", false)
    vim.schedule(function()
      annotations.add_deletion(bufnr, url, file and file.path or nil, side, s, e)
    end)
  end, opts)
end

--- Open the diff for a specific file entry.
--- @param state ReviewState
--- @param file  table  File entry from parsed diff
local function open_file_diff(state, file)
  if state.current_file and state.current_file.path == file.path then return end

  -- Fetch old + new content from the server
  local path_encoded = util.url_encode(file.path)
  http.get(state.session.url, "/api/file-content?path=" .. path_encoded, function(err, data)
    if err then
      vim.notify("Failed to load file content: " .. err, vim.log.levels.ERROR, { title = "Plannotator" })
      return
    end

    -- Close previous diff windows
    close_diff_windows(state)
    state.current_file = file

    local ft = ft_from_path(file.path)
    local old_content = data.oldContent or ""
    local new_content = data.newContent or ""

    -- Focus the list window first so splits open to its right
    vim.api.nvim_set_current_win(state.list_win)

    -- ── Old (base) buffer ─────────────────────────────────────────────────
    vim.cmd("vsplit")
    local old_win = vim.api.nvim_get_current_win()
    local old_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_win_set_buf(old_win, old_buf)
    vim.api.nvim_buf_set_name(old_buf, "plannotator://old/" .. file.path)
    vim.api.nvim_buf_set_lines(old_buf, 0, -1, false, vim.split(old_content, "\n"))
    vim.bo[old_buf].filetype   = ft
    vim.bo[old_buf].modifiable = false
    vim.bo[old_buf].buftype    = "nofile"
    vim.bo[old_buf].bufhidden  = "wipe"
    vim.bo[old_buf].swapfile   = false
    vim.wo[old_win].number     = true
    vim.wo[old_win].winbar     = " OLD: " .. file.path .. " "

    -- ── New (working) buffer ──────────────────────────────────────────────
    vim.cmd("vsplit")
    local new_win = vim.api.nvim_get_current_win()
    local new_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_win_set_buf(new_win, new_buf)
    vim.api.nvim_buf_set_name(new_buf, "plannotator://new/" .. file.path)
    vim.api.nvim_buf_set_lines(new_buf, 0, -1, false, vim.split(new_content, "\n"))
    vim.bo[new_buf].filetype   = ft
    vim.bo[new_buf].modifiable = false
    vim.bo[new_buf].buftype    = "nofile"
    vim.bo[new_buf].bufhidden  = "wipe"
    vim.bo[new_buf].swapfile   = false
    vim.wo[new_win].number     = true
    vim.wo[new_win].winbar     = " NEW: " .. file.path .. " "

    -- Apply diffthis to both
    vim.api.nvim_win_call(old_win, function() vim.cmd("diffthis") end)
    vim.api.nvim_win_call(new_win, function() vim.cmd("diffthis") end)

    -- Set annotation keymaps on diff buffers
    set_diff_keymaps(old_buf, state, "old")
    set_diff_keymaps(new_buf, state, "new")

    -- Store in state
    state.old_win = old_win
    state.new_win = new_win
    state.old_buf = old_buf
    state.new_buf = new_buf

    -- Resize: list ~20%, old ~40%, new ~40%
    local total = vim.o.columns
    vim.api.nvim_win_set_width(state.list_win, math.floor(total * 0.20))
    vim.api.nvim_win_set_width(old_win,        math.floor(total * 0.40))
    -- new_win takes remaining space

    -- Re-render file list to show selection indicator
    render_file_list(state)

    -- Focus new buffer
    vim.api.nvim_set_current_win(new_win)

    -- Update annotation extmarks for new buffers
    annotations.reapply_extmarks(state.session.url)

    -- Winbar for list window (annotation count)
    local count = annotations.count(state.session.url)
    local ann_info = count > 0
      and count .. " annotation" .. (count == 1 and "" or "s")
      or "No annotations"
    vim.wo[state.list_win].winbar = " Plannotator: Code Review  " .. ann_info
  end)
end

-- ─── Public API ───────────────────────────────────────────────────────────────

--- Open the code review UI for a session.
--- @param session table  PlannotatorSession
function M.open(session)
  -- If already open for this session, switch to it
  if _active[session.url] then
    local state = _active[session.url]
    if vim.api.nvim_buf_is_valid(state.list_buf) then
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_get_buf(win) == state.list_buf then
          vim.api.nvim_set_current_win(win)
          return
        end
      end
    end
  end

  setup_highlights()

  http.get(session.url, "/api/diff", function(err, data)
    if err then
      vim.notify("Failed to load diff: " .. err, vim.log.levels.ERROR, { title = "Plannotator" })
      return
    end

    local raw_patch = data.rawPatch or ""
    if raw_patch == "" then
      vim.notify("No diff available for this session", vim.log.levels.WARN, { title = "Plannotator" })
      return
    end

    local files = util.parse_diff_files(raw_patch)
    if #files == 0 then
      vim.notify("No changed files found in diff", vim.log.levels.WARN, { title = "Plannotator" })
      return
    end

    -- Open a new tab
    vim.cmd("tabnew")

    -- ── File list buffer (left) ───────────────────────────────────────────
    local list_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_name(list_buf, "plannotator://files/" .. session.url)
    vim.bo[list_buf].buftype   = "nofile"
    vim.bo[list_buf].bufhidden = "wipe"
    vim.bo[list_buf].swapfile  = false
    vim.bo[list_buf].modifiable = false
    vim.b[list_buf].plannotator_session_url = session.url

    local list_win = vim.api.nvim_get_current_win()
    vim.wo[list_win].number         = false
    vim.wo[list_win].relativenumber = false
    vim.wo[list_win].wrap           = false
    vim.wo[list_win].cursorline     = true
    vim.wo[list_win].winbar         = " Plannotator: Code Review "

    --- @type ReviewState
    local state = {
      session      = session,
      files        = files,
      list_buf     = list_buf,
      list_win     = list_win,
      old_buf      = nil,
      new_buf      = nil,
      old_win      = nil,
      new_win      = nil,
      current_file = nil,
    }

    _active[session.url] = state

    -- Render file list
    render_file_list(state)

    -- File list keymaps
    local km = config.options.keymaps
    local opts = { buffer = list_buf, silent = true, noremap = true }

    vim.keymap.set("n", "<CR>", function()
      local file = file_at_cursor(state)
      if file then open_file_diff(state, file) end
    end, opts)

    vim.keymap.set("n", km.approve, function() M.approve(session) end, opts)
    vim.keymap.set("n", km.deny,    function() M.deny(session) end, opts)
    vim.keymap.set("n", km.quit,    function() M.close(session) end, opts)
    vim.keymap.set("n", km.list_annotations, function()
      annotations.list_annotations(session.url)
    end, opts)

    -- Position cursor on first file
    local first_file = files[1]
    if first_file and first_file._line then
      vim.api.nvim_win_set_cursor(list_win, { first_file._line, 2 })
    end

    -- Autocmd to clean up state
    vim.api.nvim_create_autocmd("BufWipeout", {
      buffer = list_buf,
      once = true,
      callback = function()
        annotations.clear(session.url)
        _active[session.url] = nil
      end,
    })

    -- Auto-open the first file
    vim.schedule(function()
      if state and files[1] then
        open_file_diff(state, files[1])
      end
    end)
  end)
end

--- Submit review feedback (approve or with feedback).
--- @param session  table
--- @param approved boolean
local function submit(session, approved)
  local feedback = annotations.format_feedback(session.url, "")
  if not approved and feedback == "" then
    vim.notify("Please add annotations or feedback before sending.", vim.log.levels.WARN, { title = "Plannotator" })
    return
  end

  local body = {
    approved    = approved,
    feedback    = feedback,
    annotations = {},
  }

  http.post(session.url, "/api/feedback", body, function(err, _data)
    if err then
      vim.notify("Failed to submit review: " .. err, vim.log.levels.ERROR, { title = "Plannotator" })
      return
    end
    local msg = approved and "Review approved (LGTM)" or "Review feedback sent to agent"
    vim.notify(msg, vim.log.levels.INFO, { title = "Plannotator" })
    M.close(session)
  end)
end

--- Approve the code review (send LGTM).
--- @param session table
function M.approve(session)
  submit(session, true)
end

--- Send review feedback (deny / request changes).
--- @param session table
function M.deny(session)
  submit(session, false)
end

--- Close the code review tab/buffers without sending anything.
--- @param session table
function M.close(session)
  local state = _active[session.url]
  if state then
    -- Turn off diffmode on all diff windows before closing
    for _, win in ipairs({ state.old_win, state.new_win }) do
      if win and vim.api.nvim_win_is_valid(win) then
        pcall(function()
          vim.api.nvim_win_call(win, function() vim.cmd("diffoff") end)
        end)
      end
    end
    close_diff_windows(state)
  end
  annotations.clear(session.url)
  _active[session.url] = nil
  util.close_tab()
end

return M
