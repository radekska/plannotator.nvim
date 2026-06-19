# plannotator.nvim

A Neovim plugin for [Plannotator](https://plannotator.ai) — replaces the browser UI with native Neovim buffers.

Review agent plans and git diffs, add inline annotations, and send feedback back to your AI agent session — all without leaving Neovim.

## Requirements

- Neovim 0.10+
- [Plannotator](https://plannotator.ai) installed and on your `$PATH`
- `curl` available on your `$PATH`

## Installation

### lazy.nvim

```lua
{
  "backnotprop/plannotator.nvim",
  config = function()
    require("plannotator").setup()
  end,
}
```

### Manual (local path)

```lua
vim.opt.rtp:prepend("/path/to/plannotator.nvim")
require("plannotator").setup()
```

## Setup

```lua
require("plannotator").setup({
  -- Override the plannotator data directory (default: ~/.plannotator)
  data_dir = nil,

  -- Show notifications when a new session is detected
  notify = true,

  -- Buffer-local keymaps (applied only inside review sessions)
  keymaps = {
    open             = "<leader>pp", -- :Plannotator shortcut
    approve          = "<leader>pa", -- Approve plan / LGTM code review
    deny             = "<leader>pd", -- Deny / send feedback
    comment          = "gc",         -- (visual) Add comment
    suggestion       = "gs",         -- (visual) Add suggestion
    delete           = "gd",         -- (visual) Mark deletion
    list_annotations = "ga",         -- List all annotations
    quit             = "q",          -- Close review
  },
})
```

`setup()` automatically sets `PLANNOTATOR_SKIP_BROWSER_OPEN=1` for all child processes (agents run from a Neovim terminal inherit this), so the browser won't open when a session starts.

## Usage

### Running your agent

Start your agent (Claude Code, OpenCode, etc.) from a Neovim terminal buffer:

```
:terminal claude
```

When the agent enters plan mode or triggers a review, plannotator.nvim detects the new session and notifies you.

### Opening a session

Press your `open` keymap (`<leader>pp` by default), or run:

```
:Plannotator          " auto-detect mode
:Plannotator plan     " only plan-review sessions
:Plannotator review   " only code-review sessions
```

If multiple sessions are active, `vim.ui.select` lets you pick one.

### Plan review

```
┌──────────────────────────┬────────────────────────┐
│                          │                        │
│  Plan (read-only)        │  Feedback Panel        │
│  filetype=markdown       │  Write notes here      │
│                          │                        │
└──────────────────────────┴────────────────────────┘
```

| Key             | Action                                 |
|-----------------|----------------------------------------|
| `gc` (visual)   | Add comment to selected lines          |
| `gs` (visual)   | Add suggestion to selected lines       |
| `gd` (visual)   | Mark selected lines for deletion       |
| `ga`            | List all annotations                   |
| `<leader>pa`    | Approve plan (sends feedback if any)   |
| `<leader>pd`    | Deny plan (requires feedback)          |
| `q`             | Close without sending anything         |

Write free-form feedback in the right-hand panel. Lines starting with `--` are ignored. On deny, inline annotations + panel text are merged into a single feedback message for the agent.

### Code review

```
┌────────────┬──────────────────┬──────────────────┐
│ Files      │  OLD (base)      │  NEW (working)   │
│            │  read-only       │  read-only       │
│ > foo.ts   │  diffthis ◀───▶  │  diffthis        │
│   bar.lua  │                  │                  │
└────────────┴──────────────────┴──────────────────┘
```

| Key             | Action                                         |
|-----------------|------------------------------------------------|
| `<CR>`          | Open diff for file under cursor                |
| `gc` (visual)   | Add comment to selected lines                  |
| `gs` (visual)   | Add suggestion to selected lines               |
| `gd` (visual)   | Mark selected lines for deletion               |
| `ga`            | List all annotations                           |
| `<leader>pa`    | Approve (LGTM — no changes requested)          |
| `<leader>pd`    | Send feedback (requires at least 1 annotation) |
| `q`             | Close without sending anything                 |

Use standard Neovim diff motions (`]c`, `[c`) to jump between changes.

### Floating input window

When adding a comment or suggestion, a floating window opens:

| Key        | Action        |
|------------|---------------|
| `<C-s>`    | Submit        |
| `<CR>`     | Submit        |
| `<Esc>`/`q`| Cancel        |

## How it works

Plannotator starts an HTTP server on a random local port and writes a session file to `~/.plannotator/sessions/{pid}.json`. This plugin watches that directory for new files and connects to the server via HTTP (curl). The browser is suppressed via `PLANNOTATOR_SKIP_BROWSER_OPEN=1`.

All agent runtimes that use Plannotator are supported: Claude Code, OpenCode, Codex, Gemini CLI, etc.
