# search-tree.nvim

A Neovim plugin that displays search results in a tree view, similar to VSCode's search sidebar. Groups matches by directory and file, showing match counts at each level — with live-streaming search-as-you-type.

## Features

- 🌳 **Tree View**: Hierarchical display of search results grouped by directory
- ⚡ **Live Search**: Results stream in as you type, debounced and capped — no stray processes, no UI stutter
- ⏳ **Search status**: A spinner and running match count in the results title while ripgrep is still working, so big repos never look frozen
- 👁 **Preview Pane**: Syntax-highlighted file preview that follows your cursor, centered on the match
- 📊 **Match Counts**: Total matches per directory and file
- 🔍 **Ripgrep Integration**: Uses ripgrep directly (no Telescope dependency)
- 🧹 **Filter Bars**: Editable exclude/include glob bars, seeded from your config
- ⌨️ **Interactive**: Expand/collapse nodes, bubble-up collapse, Tab-cycle between panes
- 🎨 **Colorscheme-friendly**: All highlights link to standard groups (optional per-depth rainbow tree)

## Requirements

- Neovim 0.7+ (0.10+ recommended)
- [ripgrep](https://github.com/BurntSushi/ripgrep) (must be in PATH)
- Optional: [nvim-web-devicons](https://github.com/nvim-tree/nvim-web-devicons) for file icons

Run `:checkhealth search-tree` to verify your setup.

## Installation

Using [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "jwbla/search-tree.nvim",
  cmd = "SearchTree",
  keys = {
    { "<leader>pt", "<cmd>SearchTree<cr>", desc = "Search Tree" },
  },
  opts = {},
}
```

### Lazy loading

The plugin is safe to lazy-load — nothing happens at module load until
`setup()` runs, and the UI modules are only `require`d when you actually
run a search. Recommended triggers:

- `cmd = "SearchTree"` — load on `:SearchTree`.
- `keys = {...}` — load on first keypress. Prefer this over the legacy
  `keymap` setup option, since lazy.nvim then knows about the binding
  without forcing the plugin to load at startup.
- `event = "VeryLazy"` — only if you want `:checkhealth search-tree` to
  work without first running a search.

If you use `opts = {...}`, lazy.nvim calls `require("search-tree").setup(opts)`
for you. Otherwise use `config = function() require("search-tree").setup({...}) end`.

## Usage

- `:SearchTree` — open the search UI. In float mode, results appear live as you type.
- `:SearchTree <term>` — search immediately and show the results tree.

### Keybindings

**Results pane:**

| Key | Action |
| --- | --- |
| `<CR>` / `o` | Jump to match (or toggle a file/directory node) |
| `<Space>` | Toggle expansion (file or directory) |
| `l` / `<Right>` | Expand node |
| `h` / `<Left>` | Collapse node (bubbles up to the parent from leaves) |
| `a` | Toggle all directories expanded/collapsed |
| `r` | Re-run the current search |
| `q` / `<Esc>` | Close |
| `<Tab>` / `<S-Tab>` | Cycle focus: Search → Exclude → Include → Results |

**Search / Exclude / Include bars:** `<CR>` runs the search, `<Esc>` closes,
`<Tab>`/`<S-Tab>` cycle panes. Pane-cycle keys are configurable via
`keymaps.next_pane` / `keymaps.prev_pane`.

### Example

```
├─ lua (14)
│  ├─  init.lua (5)
│  ├─  plugins/lsp.lua (7)
│  └─  remap.lua (2)
└─  README.md (3)
```

Press `<Space>` on a file to expand its individual matches, `<CR>` on a match
to jump there.

## Configuration

All options with their defaults:

```lua
require("search-tree").setup({
  -- Global keymap for :SearchTree. false = disabled (use the lazy.nvim
  -- `keys` spec instead, so the plugin can lazy-load).
  keymap = false,

  -- Color tree characters by nesting depth
  rainbow_tree = false,

  -- Verbose logging (for troubleshooting)
  debug = false,

  -- Pane-cycling keys in the search UI
  keymaps = {
    next_pane = "<Tab>",
    prev_pane = "<S-Tab>",
  },

  -- Live search-as-you-type (float mode only; split mode searches on <CR>)
  live = {
    enabled = true,     -- set false to only search on <CR>
    debounce_ms = 120,  -- idle time after last keystroke before searching
    min_chars = 2,      -- minimum query length to trigger a live search
    max_results = 2000, -- stop collecting past this many matches
  },

  window = {
    position = "float",       -- "float" (4-pane layout) or "split" (side panel)
    width = 0.8,              -- fraction of screen (0..1)
    height = 0.8,
    split_position = "right", -- "left" or "right" (split mode only)
  },

  ripgrep = {
    case_sensitive = false,
    file_types = nil,         -- rg --type value, e.g. "lua"
    exclude_patterns = {},    -- globs, e.g. { "**/node_modules/*", "*.min.js" }
    include_patterns = {},    -- globs, e.g. { "*.lua", "*.md" }
  },
})
```

### Filter patterns

Exclude/include patterns use ripgrep's glob syntax (passed as `--glob !<pat>`
and `--glob <pat>`). A trailing `/*` is expanded to `/**`, so `**/libs/*`
matches everything under any `libs` directory.

Configured patterns pre-fill the Exclude/Include bars in the UI, where you can
edit them per-search as comma-separated lists (e.g. `*.lua, *.md`).

## Highlights

All groups use `default = true` links — override them from your colorscheme
or config:

| Group | Links to | Used for |
| --- | --- | --- |
| `SearchTreeTree` | `Comment` | tree characters |
| `SearchTreeDirectory` | `Directory` | directory names |
| `SearchTreeFile` | `String` | file names |
| `SearchTreeMatch` | `Normal` | match text |
| `SearchTreeRainbow1..6` | standard syntax groups | rainbow tree mode |

## API

```lua
-- One-shot search; results is a list of {file, line, column, text}
require("search-tree.search").search_async(term, opts, function(results, err) end)

-- Streaming search with cancellation
local handle = require("search-tree.search").search_live(term, opts, {
  on_batch = function(matches) end, -- coalesced batches on the main loop
  on_done = function(err, total) end,
})
handle.cancel() -- kills rg; no callbacks fire afterwards
```

Errors are typed tables `{ kind, message, details }` with kinds
`ripgrep_missing`, `ripgrep_failed`, `job_start_failed`, `invalid_args`.

## Development

```sh
make check   # stylua --check + lua-language-server diagnostics
make test    # headless test suite (needs nvim 0.9+ and rg)
make format  # stylua
```
