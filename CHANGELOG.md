# Changelog

All notable changes to search-tree.nvim will be documented in this file.

Format based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [1.0.0] - 2026-07-02

First stable release.

### Added

- **Live search-as-you-type** (float mode): results stream into the tree while ripgrep runs.
  Debounced (`live.debounce_ms`), gated on `live.min_chars`, capped at `live.max_results`
  (title shows `N+, capped`), and delivered in coalesced batches — at most one UI update per
  ~80ms, never one event per match
- `search-tree.search.search_live(term, opts, handlers)` public streaming API returning a
  cancellable handle; after `cancel()` the rg process is killed and no callbacks fire
- `live` config block (`enabled`, `debounce_ms`, `min_chars`, `max_results`) with validation
- `plugin/search-tree.lua` bootstrap — `:SearchTree` works before `setup()` is called
- Vimdoc help file (`doc/search-tree.txt`, `:h search-tree`)
- Headless test suite (31 tests, no plenary needed): parser, command builder, tree,
  renderer, config validation, streaming, cancellation (including a no-stray-process check),
  and end-to-end UI flows; `make test` + CI job on stable and nightly Neovim
- Preview guards: files over 2MB and binary files show a placeholder instead of freezing the UI
- `require("search-tree").version`
- Ripgrep-powered async search via `vim.system` (Neovim 0.10+) with `vim.fn.jobstart` fallback
- Hierarchical tree view grouping results by directory, file, and match with counts at each level
- Float mode: four-pane layout with results panel, file preview, search input, and side-by-side exclude/include bars
- Split mode: side-panel results view (left or right) with floating search/exclude/include inputs
- File preview with syntax highlighting and current match line highlighted
- Tree characters (`├─`, `└─`, `│`) with optional rainbow coloring per depth level
- File icons via optional nvim-web-devicons integration
- Expand/collapse for both directory and file nodes
- Toggle all directories expanded/collapsed with `a`
- Bubble-up collapse: pressing `h` on a leaf or already-collapsed node jumps to and collapses the parent
- Re-run current search with `r`
- Tab/S-Tab to cycle focus through Search → Exclude → Include → Results panes
- Configurable pane navigation keys via `keymaps = { next_pane, prev_pane }`
- Include bar for whitelisting file globs (e.g. `*.lua, *.py`) — only matching files are searched
- Exclude bar for blacklisting file globs, side-by-side with Include at 50/50 width
- `ripgrep.include_patterns` config option to pre-apply include globs to all searches
- `:SearchTree [term]` command — opens input prompt when no term is given
- Configurable keymap, window dimensions, split position
- Ripgrep options: case sensitivity, file type filtering, glob exclude/include patterns
- Match text truncated at 100 characters for display
- Extracted config module (`config.lua`) with validation and `vim.tbl_deep_extend` merging
- Health check module (`:checkhealth search-tree`) for Neovim version, ripgrep, devicons, and config validation
- Read-only config proxy on `require("search-tree").config`
- Telescope-style selection line highlight using extmarks with hidden cursor in results pane
- Typed error module (`search-tree.errors`) — `search.search_async` returns `{kind, message, details}` errors with kinds `ripgrep_missing`, `ripgrep_failed`, `job_start_failed`, `invalid_args`
- `search-tree.log` module gating verbose output behind a new `debug = false` config option
- LSP type annotations (`---@class` / `---@param` / `---@return`) on the public API of `init.lua`, `config.lua`, `search.lua`, `tree.lua`
- Dev tooling: `.luarc.json`, `.stylua.toml`, `.editorconfig`, `Makefile`, expanded `.gitignore`
- GitHub Actions CI workflow running stylua and lua-language-server checks

### Changed

- Buffer highlights now use extmarks in dedicated namespaces instead of the deprecated
  `nvim_buf_add_highlight` API
- `:SearchTree <term>` now routes through the full UI pipeline, so config exclude/include
  patterns seed the filter bars and `r` (refresh) keeps them
- Closing the UI returns focus to the window you came from
- Prompt-pane keymap setup deduplicated (one implementation for float and split modes)
- devicons module handle is cached instead of `pcall(require(...))` per rendered file line
- Match-text truncation is UTF-8 safe (no more split multibyte characters)
- Highlight groups now link to standard Neovim groups (`Directory`, `Comment`, `String`, `Normal`) instead of hardcoded catppuccin hex colors; works with any colorscheme
- Rainbow tree colors link to standard syntax groups (`Statement`, `Type`, `String`, `Function`, `Identifier`, `Special`) instead of hardcoded hex values
- All highlight groups use `default = true`, allowing user/colorscheme overrides

### Fixed

- **Stray ripgrep processes**: rg reads from stdin (and blocks forever) when spawned via
  `jobstart` without an explicit search path — the root cause of the reverted 2025 live-search
  attempt. All searches now pass an explicit path and close stdin, and live searches are
  killed before a new one starts and when the UI closes
- Search errors in the UI crashed with "attempt to concatenate a table value" (typed error
  was concatenated instead of formatted)
- Search terms starting with `-` (e.g. `--help`) were parsed as ripgrep flags; now passed
  via `-e`
- Overlapping searches could interleave: results are now generation-tagged and stale
  callbacks dropped
- ripgrep exit code 2 with partial per-file errors (unreadable files) discarded the good
  matches; partial results are now kept
- "No matches" feedback was silently swallowed in split mode before the results window existed
- `parse_line` mis-parsed Windows drive paths (`C:\...`) and files whose match text contains
  `:N:M:` sequences
- Re-running `setup()` with a different `keymap` leaked the previous global mapping
- Float layout no longer breaks on very small terminals (dimensions are clamped)
- Root-level file connector lines (`│`) now render correctly when the file has siblings below it
- Collapse (`h`/`<Left>`) now works from any node, not just the parent — match nodes collapse their parent file, collapsed files collapse their parent directory
- Ripgrep "No files were searched" error (exit code 2) when glob filters exclude all files is now treated as zero results instead of an error
- Stale results no longer linger in the results pane when a new search returns no matches
- Exclude patterns now use `--glob !<pattern>` instead of `--glob-negate` (correct ripgrep flag)
