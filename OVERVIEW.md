# How search-tree.nvim Works

A walkthrough of the plugin's architecture and code flow, aimed at someone getting familiar with the codebase. See [TERMINOLOGY.md](TERMINOLOGY.md) for tree-specific vocabulary used throughout.

## Module Map

There are four Lua modules under `lua/search-tree/`. Each is a file that returns a table `M = {}` with its public functions. This is the standard way Neovim plugins organize code — when some other module calls `require("search-tree.search")`, Neovim finds and loads `lua/search-tree/search.lua` and gets back that `M` table.

```
lua/search-tree/
├── init.lua    — Entry point: setup, config, orchestration
├── search.lua  — Runs ripgrep, parses raw output into match objects
├── tree.lua    — Converts flat match list into nested tree structure
├── render.lua  — Turns tree structure into display lines + highlights
└── ui.lua      — Window/buffer management, keybindings, user interaction
```

## The Full Pipeline

When the user searches for something, data flows through four transformations:

```
User types query
      │
      ▼
  search.lua     ripgrep output ──► flat list of match objects
      │
      ▼
  tree.lua        flat matches ──► nested tree (dirs → files → matches)
      │
      ▼
  render.lua      nested tree ──► display lines + highlight ranges + line map
      │
      ▼
  ui.lua          lines/highlights ──► Neovim buffer with applied highlights
```

Each stage knows nothing about the others. `search.lua` doesn't know about trees, `tree.lua` doesn't know about rendering, etc. This makes it easier to change one part without breaking the rest.

---

## Stage 1: Setup and Entry (`init.lua`)

When the user adds this plugin to their Neovim config, they call `require("search-tree").setup(opts)`. This is the standard Neovim plugin pattern.

### What setup does

```lua
-- init.lua:22-41
function M.setup(opts)
  opts = opts or {}
  config = vim.tbl_deep_extend("force", default_config, opts)

  if config.keymap then
    vim.keymap.set("n", config.keymap, function()
      M.search()
    end, { desc = "Search Tree" })
  end

  vim.api.nvim_create_user_command("SearchTree", function(opts)
    local term = opts.args
    if term == "" then
      M.search()
    else
      M.search(term)
    end
  end, { nargs = "?", desc = "Search and display results in tree view" })
end
```

Two things happen here:

1. **Config merging** — `vim.tbl_deep_extend("force", default_config, opts)` takes the default config and overlays whatever the user passed. The `"force"` means user values win when there's a conflict. The defaults live at the top of the file (`init.lua:3-17`).

2. **Registration** — It creates a keymap (default `<leader>pt`) and a `:SearchTree` command. Both call `M.search()`.

### The search orchestrator

`M.search(term)` is the main coordinator. If called without a term, it opens the input UI so the user can type one. If called with a term, it kicks off the async pipeline:

```lua
-- init.lua:45-90  (simplified)
function M.search(term)
  if not term then
    ui.open_input(config)    -- open the search prompt
    return
  end

  search.search_async(term, config.ripgrep, function(results, err)
    -- This callback fires after ripgrep finishes
    local tree_structure = tree.build_tree(results)
    local sorted_tree = tree.sort_tree(tree_structure)
    ui.show_tree(sorted_tree, term, config)
  end)
end
```

The callback pattern here is important: `search_async` runs ripgrep in the background, then calls our function with the results. The `vim.schedule()` inside `search.lua` ensures this callback runs on Neovim's main thread (required for any API calls).

---

## Stage 2: Running Ripgrep (`search.lua`)

This module's job is to run the `rg` command and turn its raw text output into structured Lua tables.

### Building the command

```lua
-- search.lua:103-124
local cmd_parts = { "rg", "--vimgrep", "--no-heading" }

if not opts.case_sensitive then
  table.insert(cmd_parts, "--ignore-case")
end

if opts.file_types then
  table.insert(cmd_parts, "--type")
  table.insert(cmd_parts, opts.file_types)
end

if opts.exclude_patterns and #opts.exclude_patterns > 0 then
  for _, pattern in ipairs(opts.exclude_patterns) do
    local rg_pattern = convert_glob_pattern(pattern)
    table.insert(cmd_parts, "--glob-negate")
    table.insert(cmd_parts, rg_pattern)
  end
end

table.insert(cmd_parts, term)
```

The `--vimgrep` flag tells ripgrep to output in the format `file:line:column:text`, one match per line. This is a well-known format that's easy to parse.

### Async execution with fallback

The module has two code paths for running the command (`search.lua:127-157` and `search.lua:159-213`):

- **Neovim 0.10+**: Uses `vim.system()`, a newer built-in async API.
- **Older Neovim**: Falls back to `vim.fn.jobstart()`, which uses callbacks for stdout/stderr/exit.

Both paths do the same thing: run `rg`, collect stdout, call back with results. The key detail is `vim.schedule()`:

```lua
-- search.lua:131-133
vim.system(cmd_parts, { cwd = cwd, text = true }, function(obj)
  vim.schedule(function()    -- <-- must schedule into main loop
    -- ... parse and callback ...
  end)
end)
```

Neovim is single-threaded for API calls. The `vim.system` callback runs on a different thread, so we must use `vim.schedule()` to bounce back to the main loop before touching any Neovim APIs.

### Parsing one line

```lua
-- search.lua:49-68
function M.parse_line(line)
  local file, line_num, col, text = line:match("^([^:]+):(%d+):(%d+):(.+)$")
  if not file then return nil end

  file = file:gsub("^%.%/", "")  -- strip leading ./

  return {
    file = file,
    line = tonumber(line_num),
    column = tonumber(col),
    text = text:gsub("^%s+", ""):gsub("%s+$", ""),
  }
end
```

The Lua pattern `^([^:]+):(%d+):(%d+):(.+)$` splits `src/main.lua:10:5:local foo = bar` into four captures. The `./` stripping normalizes paths so `./src/main.lua` and `src/main.lua` don't create duplicate tree entries later.

After this stage, we have a flat list like:

```lua
{
  { file = "src/main.lua",    line = 10, column = 5,  text = "local foo = bar" },
  { file = "src/main.lua",    line = 25, column = 1,  text = "function bar()" },
  { file = "src/util.lua",    line = 3,  column = 1,  text = "require('foo')" },
  { file = "README.md",       line = 1,  column = 1,  text = "# Title" },
}
```

---

## Stage 3: Building the Tree (`tree.lua`)

This module takes that flat list and creates a nested directory structure, like a filesystem.

### How tree building works

```lua
-- tree.lua:66-91
function M.build_tree(results)
  local root = {
    name = ".", path = ".", count = 0, dirs = {}, files = {},
  }

  for _, match in ipairs(results) do
    local parts = vim.split(match.file, "/", { plain = true })
    local file_node = get_or_create_node(root, parts, true)
    table.insert(file_node.matches, match)
    file_node.count = file_node.count + 1
  end

  calculate_counts(root)
  return root
end
```

For each match, it splits the file path by `/` and walks down the tree, creating directory and file nodes as needed. The helper `get_or_create_node` (`tree.lua:4-43`) does the actual walking:

```lua
-- tree.lua:4-43  (simplified)
local function get_or_create_node(tree, path_parts, is_file)
  local current = tree

  for i, part in ipairs(path_parts) do
    local is_last = i == #path_parts

    if is_last and is_file then
      -- Create file node under current directory
      current.files[part] = current.files[part] or {
        name = part, path = table.concat(path_parts, "/"),
        count = 0, matches = {},
      }
      return current.files[part]
    else
      -- Create or traverse into directory node
      current.dirs[part] = current.dirs[part] or {
        name = part, path = table.concat(path_parts, "/", 1, i),
        count = 0, dirs = {}, files = {},
      }
      current = current.dirs[part]
    end
  end
end
```

For the path `src/main.lua`, this creates `root.dirs["src"]` (a directory node), then `root.dirs["src"].files["main.lua"]` (a file node). For `README.md` (no directory), it creates `root.files["README.md"]` directly on root.

### Sorting

After building, `sort_tree()` converts the `dirs` and `files` hash tables into sorted arrays. Lua hash tables (`pairs()`) have no guaranteed order, so we need explicit sorted arrays for consistent display:

```lua
-- tree.lua:94-119
local function sort_node(node)
  if node.dirs then
    local sorted_dirs = {}
    for name, dir in pairs(node.dirs) do
      sort_node(dir)  -- recurse first
      table.insert(sorted_dirs, { name = name, node = dir })
    end
    table.sort(sorted_dirs, function(a, b) return a.name < b.name end)
    node.sorted_dirs = sorted_dirs
  end
  -- same for files...
end
```

After this, each node has both `dirs`/`files` (hash lookup) and `sorted_dirs`/`sorted_files` (ordered for rendering).

### The resulting structure

```lua
root = {
  name = ".", path = ".", count = 4,
  sorted_dirs = {
    { name = "src", node = {
      name = "src", path = "src", count = 3,
      sorted_files = {
        { name = "main.lua", node = { path = "src/main.lua", count = 2, matches = {...} } },
        { name = "util.lua", node = { path = "src/util.lua", count = 1, matches = {...} } },
      }
    }}
  },
  sorted_files = {
    { name = "README.md", node = { path = "README.md", count = 1, matches = {...} } },
  }
}
```

---

## Stage 4: Rendering (`render.lua`)

This is where the tree data becomes visual text. The renderer produces three things:

1. **`lines`** — An array of strings, one per display line
2. **`highlights`** — An array of `{hl_group, line_num, start_col, end_col}` tuples
3. **`line_map`** — An array mapping each line number to its node data (used for interaction)

### The entry point

```lua
-- render.lua:187-275
function M.render_tree(root_node, expanded_files, expanded_dirs, config)
  local lines, highlights, line_map = {}, {}, {}

  if root_node.name == "." and root_node.sorted_dirs then
    -- Render top-level directories
    for dir_idx, dir_entry in ipairs(root_node.sorted_dirs) do
      local is_last = dir_idx == #root_node.sorted_dirs
                      and (not root_node.sorted_files or #root_node.sorted_files == 0)
      render_node(dir_entry.node, expanded_dirs, expanded_files,
                  "", is_last, lines, highlights, line_map, 0, {}, rainbow)
    end
    -- Then render root-level files...
  end

  return lines, highlights, line_map
end
```

The root node (`.`) itself is never displayed — we jump straight to its children. The `is_last` calculation determines whether to use `└─` (last sibling) or `├─` (more siblings follow). This is also how the renderer decides connector lines: a last sibling's children are indented with spaces, while a non-last sibling's children get a `│` connector.

### Recursive node rendering

The `render_node` function (`render.lua:44-184`) is the workhorse. It renders a directory node, then conditionally recurses into its children. Here's the core logic (simplified):

```lua
-- render.lua:44-92  (simplified)
local function render_node(node, ..., indent_prefix, is_last, ...)
  local tree_char = is_last and "└─" or "├─"

  -- 1. Render this directory's line
  local dir_line = string.format("%s%s %s (%d)", indent_prefix, tree_char, node.name, node.count)
  table.insert(lines, dir_line)
  table.insert(line_map, { type = "directory", path = node.path, ... })

  -- 2. Stop here if collapsed
  if not is_expanded then return end

  -- 3. Build indent for children
  local connector = is_last and "  " or "│ "
  local new_indent = indent_prefix .. connector

  -- 4. Recurse into subdirectories
  for dir_idx, dir_entry in ipairs(node.sorted_dirs) do
    render_node(dir_entry.node, ..., new_indent, is_last_dir, ...)
  end

  -- 5. Render files and their matches
  for file_idx, file_entry in ipairs(node.sorted_files) do
    -- render file line, then if expanded, render match lines
  end
end
```

The indent builds up as recursion goes deeper. Each level appends either `"│ "` (parent has more siblings) or `"  "` (parent was the last sibling). This is how the tree lines connect properly.

### The line map

This is the bridge between what the user *sees* and what the code *knows*. Each entry in the `line_map` array corresponds to a buffer line and tells the UI module what's at that position:

```lua
-- Directory entries (render.lua:63)
{ type = "directory", path = "src", node = <dir_node>, expanded = true }

-- File entries (render.lua:132)
{ type = "file", path = "src/main.lua", node = <file_node>, expanded = false }

-- Match entries (render.lua:173-179)
{ type = "match", path = "src/main.lua", line = 10, column = 5, text = "local foo" }
```

When the user presses `<CR>` on line 7, the UI module looks up `line_map[7]` to decide what to do — toggle expansion, jump to a file location, etc.

### Highlights

Highlights are stored as tuples and applied to the buffer after rendering. Each tuple specifies a highlight group, line number, and byte range:

```lua
-- render.lua:61-62
{ "SearchTreeDirectory", line_num, name_start, -1 }  -- directory name in blue
-- render.lua:123
{ "SearchTreeFile", line_num, name_start, -1 }       -- file name in green
-- render.lua:172
{ "SearchTreeMatch", line_num, content_start, -1 }   -- match text in white
```

The highlight groups are defined in `setup_highlights()` (`render.lua:278-286`) with hardcoded Catppuccin-style colors.

---

## Stage 5: UI and Interaction (`ui.lua`)

This is the largest module. It manages all Neovim windows/buffers, handles user input, and re-renders the tree when expansion state changes.

### Centralized state

All UI state lives in a single table at the top of the file:

```lua
-- ui.lua:3-20
local state = {
  buf = nil,           -- results buffer handle
  win = nil,           -- results window handle
  input_buf = nil,     -- search input buffer
  input_win = nil,     -- search input window
  preview_buf = nil,   -- file preview buffer
  preview_win = nil,   -- file preview window
  preview_path = nil,  -- currently previewed file (avoids re-reading)
  tree_data = nil,     -- the tree structure (kept for re-rendering)
  expanded_files = {}, -- { ["src/main.lua"] = true } — which files are expanded
  expanded_dirs = {},  -- { ["src"] = false } — which dirs are collapsed (nil = expanded)
  line_map = {},       -- current line_map from render
  search_term = "",    -- current search query
  config = {},         -- current config
  previous_win = nil,  -- window to return to after closing
  updating = false,    -- re-entrancy guard for preview updates
  closing = false,     -- re-entrancy guard for close
}
```

This table is the "single source of truth" for the entire UI. Every function reads from and writes to it.

Note the asymmetry in expansion defaults: directories default to **expanded** (a `nil` value means expanded, only explicit `false` means collapsed), while files default to **collapsed** (only explicit `true` means expanded). This is why you see `expanded_dirs[path] ~= false` vs `expanded_files[path] or false` throughout.

### Float layout

`create_float_layout` (`ui.lua:225-324`) creates three floating windows arranged side-by-side with an input bar below:

```
┌─── Results ────────┐┌─── Preview ────────┐
│ ├─ src (5)         ││  1: local M = {}    │
│ │ ├─ main.lua (3)  ││  2:                 │
│ │ └─ util.lua (2)  ││  3: function ...    │
│ └─ README.md (1)   ││  4:   ...           │
└────────────────────┘└─────────────────────┘
┌─── Search ────────────────────────────────┐
│ function                                   │
└────────────────────────────────────────────┘
```

Each window gets its own buffer. The results buffer is `nofile` and non-modifiable (we unlock it briefly to write lines, then lock it again). An autocommand on `CursorMoved` in the results buffer triggers `update_preview()` to show the file under the cursor.

### The re-render cycle

When the user expands or collapses something, the cycle is:

1. Update `state.expanded_files` or `state.expanded_dirs`
2. Call `M.show_tree()` which re-renders everything
3. Restore cursor position

For example, `toggle_expansion` (`ui.lua:560-578`):

```lua
function M.toggle_expansion()
  local line_num = vim.api.nvim_win_get_cursor(state.win)[1]
  local line_info = state.line_map[line_num]

  if line_info.type == "file" then
    state.expanded_files[line_info.path] = not state.expanded_files[line_info.path]
  elseif line_info.type == "directory" then
    local currently_expanded = state.expanded_dirs[line_info.path] ~= false
    state.expanded_dirs[line_info.path] = not currently_expanded
  end

  M.show_tree(state.tree_data, state.search_term, state.config)
  pcall(vim.api.nvim_win_set_cursor, state.win, { line_num, 0 })
end
```

`show_tree` (`ui.lua:454-538`) calls `render.render_tree()` with the current expansion state, writes the new lines into the buffer, and applies highlights. The tree data itself doesn't change — only the expansion state tables change, and the renderer uses those to decide what to show.

### Collapse with bubble-up

The `collapse` function (`ui.lua:686-746`) implements standard tree navigation: if the current node is already collapsed (or is a leaf), it finds the parent and collapses that instead. It walks backward through `line_map` to find the parent:

```lua
-- ui.lua:693-702  (match node case)
if line_info.type == "match" then
  for i = line_num - 1, 1, -1 do
    if state.line_map[i].type == "file" and state.line_map[i].path == line_info.path then
      state.expanded_files[line_info.path] = false
      M.show_tree(state.tree_data, state.search_term, state.config)
      pcall(vim.api.nvim_win_set_cursor, state.win, { i, 0 })
      return
    end
  end
end
```

Walking backward works because parents always appear on earlier lines than their children in the rendered output.

### Jumping to matches

When the user presses `<CR>` on a match node (`ui.lua:584-614`), the behavior depends on window mode:

- **Float mode**: Closes the entire UI, opens the file, and jumps to the line/column.
- **Split mode**: Opens the file in the *previous* window (the one the user was in before opening the tree), jumps there, then returns focus to the tree. This lets users browse multiple matches without losing the tree.

### Preview updates

The `update_preview` function (`ui.lua:87-168`) fires on every cursor movement in the results buffer. It reads the file path from `line_map`, loads the file into the preview buffer (with caching via `state.preview_path` to avoid re-reading the same file), detects the filetype for syntax highlighting, and scrolls to the matched line with a `Visual` highlight.

---

## Key Patterns to Know

### `pcall` everywhere

You'll see `pcall(vim.api.nvim_win_set_cursor, ...)` rather than direct calls. `pcall` catches errors — if the window was closed between us checking and calling, it won't crash the plugin. This is defensive programming for async/event-driven code where state can change under you.

### Re-entrancy guards

The `state.updating` and `state.closing` flags prevent functions from running while they're already in progress. Without these, closing a window could trigger the `WinClosed` autocommand, which calls `close()` again, leading to double-free errors.

### `vim.schedule`

Any code that runs outside the main Neovim event loop (like async callbacks) must use `vim.schedule()` before calling Neovim APIs. This is a hard requirement — calling `vim.api.*` from a background thread will crash Neovim.
