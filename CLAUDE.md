# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

search-tree.nvim is a Neovim plugin (Lua) that displays ripgrep search results in a hierarchical tree view grouped by directory and file, with match counts at each level. Requires Neovim 0.7+ and ripgrep in PATH. Optional nvim-web-devicons for file icons.

## Development

No build system, test framework, or linter is configured yet. To test changes, load the plugin in Neovim from the local path (e.g., via lazy.nvim `dir` option or by adding the repo to `runtimepath`).

## Architecture

Four modules in `lua/search-tree/`, each returning a table `M = {}`:

- **init.lua** — Entry point. `M.setup(opts)` merges user config with defaults, registers the `:SearchTree` command and keymap. `M.search(term)` orchestrates the full flow.
- **search.lua** — Executes ripgrep asynchronously (`vim.system` on 0.10+, falls back to `vim.fn.jobstart`), parses vimgrep-format output into `{file, line, column, text}` match objects.
- **tree.lua** — `M.build_tree(results)` converts flat matches into a nested tree structure with dirs/files/matches and recursive match counts. `M.sort_tree()` sorts alphabetically.
- **ui.lua** — Manages all UI state (buffer, window, expansion tracking, line-to-node mapping). Creates float or split windows, handles keybindings (`<CR>`, `<Space>`, `h/l`, `a`, `o`, `r`, `q`), and navigation to match locations.
- **render.lua** — Generates display lines with tree characters (`├─`, `└─`, `│`), applies syntax highlighting (with optional rainbow mode per depth), and builds the line map for navigation.

**Data flow:** User input → `init.search()` → `search.search_async()` → `tree.build_tree()` → `ui.show_tree()` → `render.render_tree()` → buffer update with highlights.

## Key Patterns

- Config uses `vim.deepcopy()` for defaults and `vim.tbl_deep_extend("force", ...)` for merging
- UI state is centralized in a `state` table in ui.lua (buf/win handles, expanded nodes, line map)
- Async callbacks use `vim.schedule()` to ensure main-loop execution
- Paths are normalized (leading `./` stripped) for consistent tree keys
- Match text is truncated at 100 characters for display
