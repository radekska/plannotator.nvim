--- plannotator.nvim — shared annotation logic
--- Handles visual-select → comment/suggestion/deletion, virtual text, signs,
--- floating input window, and feedback formatting.
local M = {}

-- ─── State ────────────────────────────────────────────────────────────────────

--- Per-session annotation storage.
--- Key: session URL (string), value: list of Annotation tables.
--- @type table<string, table[]>
local _store = {}

--- Extmark namespace used for virtual text / signs.
local _ns = vim.api.nvim_create_namespace("plannotator_annotations")

-- ─── Highlight groups ─────────────────────────────────────────────────────────

local function setup_highlights()
  vim.api.nvim_set_hl(0, "PlannotatorComment",    { fg = "#61afef", bold = false, default = true })
  vim.api.nvim_set_hl(0, "PlannotatorSuggestion", { fg = "#98c379", bold = false, default = true })
  vim.api.nvim_set_hl(0, "PlannotatorDeletion",   { fg = "#e06c75", bold = false, default = true })
  vim.api.nvim_set_hl(0, "PlannotatorVirtText",   { fg = "#abb2bf", italic = true, default = true })
end

-- ─── Internal helpers ─────────────────────────────────────────────────────────

--- Generate a simple unique ID.
local function gen_id()
  return tostring(math.floor(vim.uv.now())) .. "_" .. tostring(math.random(100000, 999999))
end

--- Ensure the annotation store exists for a session.
--- @param session_url string
local function ensure_store(session_url)
  if not _store[session_url] then _store[session_url] = {} end
end

--- Get lines from a buffer range (0-indexed start, exclusive end).
--- @param bufnr number
--- @param line_start number  1-indexed
--- @param line_end   number  1-indexed
--- @return string
local function get_selected_text(bufnr, line_start, line_end)
  local lines = vim.api.nvim_buf_get_lines(bufnr, line_start - 1, line_end, false)
  return table.concat(lines, "\n")
end

--- Apply virtual text extmark for an annotation on its buffer.
--- @param annotation table
local function apply_extmark(annotation)
  local bufnr = annotation._bufnr
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then return end

  local icon, hl
  if annotation.type == "comment" then
    icon, hl = "💬", "PlannotatorComment"
  elseif annotation.type == "suggestion" then
    icon, hl = "💡", "PlannotatorSuggestion"
  else -- deletion
    icon, hl = "✗ ", "PlannotatorDeletion"
  end

  local preview = annotation.text or ""
  if #preview > 60 then preview = preview:sub(1, 57) .. "…" end

  -- Sign + virtual text on the first line of the annotation
  local row = annotation.line_start - 1 -- 0-indexed
  local extmark_id = vim.api.nvim_buf_set_extmark(bufnr, _ns, row, 0, {
    id = annotation._extmark_id,
    sign_text = icon,
    sign_hl_group = hl,
    virt_text = { { " " .. preview, "PlannotatorVirtText" } },
    virt_text_pos = "eol",
    hl_mode = "combine",
    -- Strikethrough highlight for deletion type
    hl_group = annotation.type == "deletion" and "PlannotatorDeletion" or nil,
    end_row = annotation.type == "deletion" and (annotation.line_end - 1) or nil,
  })
  annotation._extmark_id = extmark_id
end

--- Open a floating window for the user to type a comment / suggestion.
--- Calls on_submit(text, extra) when the user submits.
--- @param prompt   string   Window title
--- @param on_submit fun(text: string, extra: string|nil)
--- @param has_extra boolean  If true, show a second section for replacement code
local function open_input_float(prompt, on_submit, has_extra)
  local width = math.min(80, math.floor(vim.o.columns * 0.7))
  local height = has_extra and 12 or 6

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].filetype = "markdown"

  -- Seed content
  local lines = {}
  if has_extra then
    table.insert(lines, "-- Comment (lines above separator are the comment):")
    table.insert(lines, "")
    table.insert(lines, "-- ────────────────────────────────────────")
    table.insert(lines, "-- Replacement code (lines below separator):")
    table.insert(lines, "")
  else
    table.insert(lines, "-- " .. prompt .. " (lines starting with -- are ignored)")
    table.insert(lines, "")
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)

  local row = math.floor((vim.o.lines - height) / 2)
  local col = math.floor((vim.o.columns - width) / 2)

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = row,
    col = col,
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    title = " " .. prompt .. " ",
    title_pos = "center",
  })
  vim.wo[win].wrap = true
  vim.wo[win].conceallevel = 0

  -- Move cursor to the first editable line
  vim.api.nvim_win_set_cursor(win, { 2, 0 })

  -- Helper: collect text from the buffer
  local function collect()
    local all = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local comment_lines, extra_lines = {}, {}
    local past_separator = false

    for _, line in ipairs(all) do
      if line:match("^%-%-") then
        if line:match("Replacement code") then past_separator = true end
        -- skip comment lines
      else
        if has_extra and past_separator then
          table.insert(extra_lines, line)
        else
          table.insert(comment_lines, line)
        end
      end
    end

    -- Trim trailing empty lines
    while #comment_lines > 0 and comment_lines[#comment_lines] == "" do
      table.remove(comment_lines)
    end
    while #extra_lines > 0 and extra_lines[#extra_lines] == "" do
      table.remove(extra_lines)
    end

    local text = table.concat(comment_lines, "\n")
    local extra = has_extra and table.concat(extra_lines, "\n") or nil
    return text, extra
  end

  -- Submit: <C-s> in insert mode or <leader>s in normal mode
  local function submit()
    local text, extra = collect()
    vim.api.nvim_win_close(win, true)
    vim.api.nvim_buf_delete(buf, { force = true })
    if text ~= "" then
      on_submit(text, extra)
    end
  end

  local function cancel()
    vim.api.nvim_win_close(win, true)
    vim.api.nvim_buf_delete(buf, { force = true })
  end

  vim.keymap.set("i", "<C-s>", submit, { buffer = buf, silent = true })
  vim.keymap.set("n", "<C-s>", submit, { buffer = buf, silent = true })
  vim.keymap.set("n", "<CR>",  submit, { buffer = buf, silent = true })
  vim.keymap.set("n", "<Esc>", cancel, { buffer = buf, silent = true })
  vim.keymap.set("n", "q",     cancel, { buffer = buf, silent = true })
end

-- ─── Public API ───────────────────────────────────────────────────────────────

--- Add a comment annotation on the visually-selected lines.
--- @param bufnr      number
--- @param session_url string
--- @param file_path  string|nil   nil for plan buffers
--- @param side       "old"|"new"|nil
--- @param line_start number  1-indexed
--- @param line_end   number  1-indexed (inclusive)
function M.add_comment(bufnr, session_url, file_path, side, line_start, line_end)
  setup_highlights()
  local original_text = get_selected_text(bufnr, line_start, line_end)

  open_input_float("Add Comment", function(text)
    ensure_store(session_url)
    local annotation = {
      id            = gen_id(),
      type          = "comment",
      text          = text,
      file_path     = file_path,
      line_start    = line_start,
      line_end      = line_end,
      side          = side,
      original_text = original_text,
      _bufnr        = bufnr,
    }
    table.insert(_store[session_url], annotation)
    apply_extmark(annotation)
  end, false)
end

--- Add a suggestion annotation (comment + replacement code).
--- @param bufnr      number
--- @param session_url string
--- @param file_path  string|nil
--- @param side       "old"|"new"|nil
--- @param line_start number
--- @param line_end   number
function M.add_suggestion(bufnr, session_url, file_path, side, line_start, line_end)
  setup_highlights()
  local original_text = get_selected_text(bufnr, line_start, line_end)

  open_input_float("Add Suggestion", function(text, replacement)
    ensure_store(session_url)
    local annotation = {
      id              = gen_id(),
      type            = "suggestion",
      text            = text,
      suggested_code  = replacement,
      file_path       = file_path,
      line_start      = line_start,
      line_end        = line_end,
      side            = side,
      original_text   = original_text,
      _bufnr          = bufnr,
    }
    table.insert(_store[session_url], annotation)
    apply_extmark(annotation)
  end, true)
end

--- Add a deletion annotation (no input window — immediate).
--- @param bufnr      number
--- @param session_url string
--- @param file_path  string|nil
--- @param side       "old"|"new"|nil
--- @param line_start number
--- @param line_end   number
function M.add_deletion(bufnr, session_url, file_path, side, line_start, line_end)
  setup_highlights()
  local original_text = get_selected_text(bufnr, line_start, line_end)

  ensure_store(session_url)
  local annotation = {
    id            = gen_id(),
    type          = "deletion",
    text          = nil,
    file_path     = file_path,
    line_start    = line_start,
    line_end      = line_end,
    side          = side,
    original_text = original_text,
    _bufnr        = bufnr,
  }
  table.insert(_store[session_url], annotation)
  apply_extmark(annotation)
  vim.notify("Deletion marked (lines " .. line_start .. "-" .. line_end .. ")", vim.log.levels.INFO, { title = "Plannotator" })
end

--- List all annotations for a session in a floating window.
--- @param session_url string
function M.list_annotations(session_url)
  setup_highlights()
  local annotations = _store[session_url] or {}
  if #annotations == 0 then
    vim.notify("No annotations yet", vim.log.levels.INFO, { title = "Plannotator" })
    return
  end

  -- Build display lines
  local lines = { " Annotations (" .. #annotations .. ")", "" }
  local annotation_rows = {} -- map display line index → annotation
  for i, ann in ipairs(annotations) do
    local location = ann.file_path
      and (ann.file_path .. ":" .. ann.line_start .. (ann.line_end ~= ann.line_start and ("-" .. ann.line_end) or ""))
      or ("plan:" .. ann.line_start .. (ann.line_end ~= ann.line_start and ("-" .. ann.line_end) or ""))
    local preview = (ann.text or "(deletion)"):gsub("\n", " ")
    if #preview > 50 then preview = preview:sub(1, 47) .. "…" end
    local line = string.format("  [%s] %s — %s", ann.type:sub(1, 1):upper(), location, preview)
    table.insert(lines, line)
    annotation_rows[#lines] = { index = i, annotation = ann }
  end
  table.insert(lines, "")
  table.insert(lines, "  <CR> jump · dd delete · q close")

  local width = math.min(90, math.floor(vim.o.columns * 0.75))
  local height = math.min(#lines + 2, math.floor(vim.o.lines * 0.5))

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_buf_set_option(buf, "modifiable", false)

  local row = math.floor((vim.o.lines - height) / 2)
  local col = math.floor((vim.o.columns - width) / 2)
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = row, col = col,
    width = width, height = height,
    style = "minimal", border = "rounded",
    title = " Plannotator Annotations ", title_pos = "center",
  })

  local function close()
    pcall(vim.api.nvim_win_close, win, true)
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end

  -- Jump to annotation location
  vim.keymap.set("n", "<CR>", function()
    local cursor_line = vim.api.nvim_win_get_cursor(win)[1]
    local row_info = annotation_rows[cursor_line]
    if not row_info then return end
    local ann = row_info.annotation
    close()
    -- Try to find a window containing this annotation's buffer
    if ann._bufnr and vim.api.nvim_buf_is_valid(ann._bufnr) then
      for _, w in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_get_buf(w) == ann._bufnr then
          vim.api.nvim_set_current_win(w)
          vim.api.nvim_win_set_cursor(w, { ann.line_start, 0 })
          return
        end
      end
    end
  end, { buffer = buf, silent = true })

  -- Delete annotation
  vim.keymap.set("n", "dd", function()
    local cursor_line = vim.api.nvim_win_get_cursor(win)[1]
    local row_info = annotation_rows[cursor_line]
    if not row_info then return end
    local ann = row_info.annotation
    -- Remove extmark
    if ann._extmark_id and ann._bufnr and vim.api.nvim_buf_is_valid(ann._bufnr) then
      pcall(vim.api.nvim_buf_del_extmark, ann._bufnr, _ns, ann._extmark_id)
    end
    -- Remove from store
    table.remove(_store[session_url], row_info.index)
    close()
    -- Re-open refreshed list
    vim.schedule(function() M.list_annotations(session_url) end)
  end, { buffer = buf, silent = true })

  vim.keymap.set("n", "q",    close, { buffer = buf, silent = true })
  vim.keymap.set("n", "<Esc>",close, { buffer = buf, silent = true })

  _ = win -- suppress unused warning
end

--- Format all annotations + global feedback into a feedback string for the server.
--- @param session_url   string
--- @param global_feedback string  Free-form text from the feedback buffer
--- @return string
function M.format_feedback(session_url, global_feedback)
  local annotations = _store[session_url] or {}
  local parts = {}

  -- Group annotations by file (nil = plan)
  local by_file = {}
  local file_order = {}
  for _, ann in ipairs(annotations) do
    local key = ann.file_path or "__plan__"
    if not by_file[key] then
      by_file[key] = {}
      table.insert(file_order, key)
    end
    table.insert(by_file[key], ann)
  end

  for _, key in ipairs(file_order) do
    local group = by_file[key]
    if key == "__plan__" then
      table.insert(parts, "## Plan Annotations")
    else
      table.insert(parts, "## " .. key)
    end

    for _, ann in ipairs(group) do
      local location = key == "__plan__"
        and ("Lines " .. ann.line_start .. (ann.line_end ~= ann.line_start and "-" .. ann.line_end or ""))
        or ("Lines " .. ann.line_start .. (ann.line_end ~= ann.line_start and "-" .. ann.line_end or "") ..
            (ann.side and (" (" .. ann.side .. ")") or ""))

      if ann.type == "deletion" then
        table.insert(parts, string.format("\n### %s [DELETION]\n> %s",
          location,
          ann.original_text:gsub("\n", "\n> ")
        ))
      elseif ann.type == "suggestion" then
        table.insert(parts, string.format("\n### %s [SUGGESTION]\n> %s\n\n%s\n\nSuggested replacement:\n```\n%s\n```",
          location,
          ann.original_text:gsub("\n", "\n> "),
          ann.text or "",
          ann.suggested_code or ""
        ))
      else -- comment
        table.insert(parts, string.format("\n### %s\n> %s\n\n%s",
          location,
          ann.original_text:gsub("\n", "\n> "),
          ann.text or ""
        ))
      end
    end
  end

  -- Append global feedback
  local trimmed = (global_feedback or ""):match("^%s*(.-)%s*$")
  if trimmed ~= "" then
    if #parts > 0 then
      table.insert(parts, "\n---\n")
    end
    table.insert(parts, "## Feedback\n\n" .. trimmed)
  end

  return table.concat(parts, "\n")
end

--- Return a count of annotations for a session.
--- @param session_url string
--- @return number
function M.count(session_url)
  return #(_store[session_url] or {})
end

--- Clear all annotations and extmarks for a session.
--- @param session_url string
function M.clear(session_url)
  local annotations = _store[session_url] or {}
  for _, ann in ipairs(annotations) do
    if ann._bufnr and vim.api.nvim_buf_is_valid(ann._bufnr) and ann._extmark_id then
      pcall(vim.api.nvim_buf_del_extmark, ann._bufnr, _ns, ann._extmark_id)
    end
  end
  _store[session_url] = nil
end

--- Re-apply extmarks for all annotations of a session (e.g., after buffer reload).
--- @param session_url string
function M.reapply_extmarks(session_url)
  setup_highlights()
  for _, ann in ipairs(_store[session_url] or {}) do
    apply_extmark(ann)
  end
end

return M
