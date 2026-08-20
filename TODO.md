# TODO

Items to improve search-tree.nvim to match folke's plugin standards.

## High Priority

- [x] Remove excessive debug vim.notify calls - replace with optional debug logging or remove entirely (reduced from 27 to 6 essential notifications)
- [x] Implement `:checkhealth search-tree` command to check ripgrep availability and configuration

  **Why high priority:** Users who install the plugin without ripgrep get a cryptic error at
  search time. A checkhealth module surfaces this immediately with actionable guidance. It's also
  expected by the Neovim ecosystem — users run `:checkhealth` as a first step when debugging.

  **What it looks like:** New file `lua/search-tree/health.lua` using the `vim.health` API:
  ```lua
  local M = {}
  function M.check()
    vim.health.start("search-tree")
    -- Check ripgrep
    if vim.fn.executable("rg") == 1 then
      local version = vim.fn.system("rg --version"):match("ripgrep (%S+)")
      vim.health.ok("ripgrep found: " .. (version or "unknown version"))
    else
      vim.health.error("ripgrep (rg) not found in PATH", {
        "Install from https://github.com/BurntSushi/ripgrep",
      })
    end
    -- Check Neovim version
    if vim.fn.has("nvim-0.7") == 1 then
      vim.health.ok("Neovim >= 0.7")
    else
      vim.health.error("Neovim 0.7+ required")
    end
    -- Check optional deps
    local icons_ok = pcall(require, "nvim-web-devicons")
    if icons_ok then
      vim.health.ok("nvim-web-devicons found")
    else
      vim.health.info("nvim-web-devicons not found (optional, for file icons)")
    end
    -- Validate config
    local config = require("search-tree").config  -- needs M.config getter first
    if config then
      if config.window.position ~= "float" and config.window.position ~= "split" then
        vim.health.warn("window.position should be 'float' or 'split'")
      end
    end
  end
  return M
  ```

- [x] Refactor config handling to use opts pattern - keep default_config immutable and merge opts properly

  **Why high priority:** Currently `default_config` is defined at module level and `config` is
  initialized as `vim.deepcopy(default_config)`. This is mostly fine, but calling `M.setup()`
  multiple times mutates the module-level `config` each time without resetting from defaults first.
  A second `setup({window = {position = "split"}})` would keep stale keys from the first call
  rather than cleanly re-merging from the immutable defaults.

  **What it looks like:** One-line fix in `M.setup()`:
  ```lua
  function M.setup(opts)
    opts = opts or {}
    -- Always merge from a fresh copy of defaults, not the existing config
    config = vim.tbl_deep_extend("force", vim.deepcopy(default_config), opts)
    -- ...
  end
  ```
  The key change is `vim.deepcopy(default_config)` inside setup instead of relying on the
  module-level copy. This ensures repeated `setup()` calls always start from clean defaults.

- [x] Add M.config getter function to allow accessing config after setup (common pattern in folke plugins)

  **Why high priority:** Config is currently a module-local variable in init.lua — invisible to
  other modules and user scripts. The health check module needs it, other plugins that integrate
  with search-tree need it, and users expect `require("search-tree").config` to work (this is
  the standard pattern in trouble.nvim, lazy.nvim, noice.nvim, etc.).

  **What it looks like:** Expose as a read-only property in init.lua:
  ```lua
  -- After M.setup, allow read access
  M.config = setmetatable({}, {
    __index = function(_, key)
      return config[key]
    end,
    __newindex = function()
      error("use setup() to change configuration")
    end,
  })
  ```
  Or the simpler approach (what most folke plugins actually do):
  ```lua
  M.config = config  -- set at end of M.setup()
  ```

- [x] Add validation for configuration options (e.g., validate position is float/split, width/height are 0-1)

  **Why high priority:** Invalid config silently breaks things. Setting `position = "left"` does
  nothing and falls through to float. Setting `width = 200` creates an off-screen window.
  Validating early in `setup()` catches typos and misconfiguration before they manifest as weird
  UI bugs that are hard to trace back to config.

  **What it looks like:** Validation helper called at the end of `M.setup()`:
  ```lua
  local function validate_config(cfg)
    vim.validate({
      ["window.position"] = { cfg.window.position, function(v)
        return v == "float" or v == "split"
      end, "'float' or 'split'" },
      ["window.width"] = { cfg.window.width, function(v)
        return type(v) == "number" and v > 0 and v <= 1
      end, "number between 0 and 1" },
      ["window.height"] = { cfg.window.height, function(v)
        return type(v) == "number" and v > 0 and v <= 1
      end, "number between 0 and 1" },
      ["ripgrep.case_sensitive"] = { cfg.ripgrep.case_sensitive, "boolean" },
      ["ripgrep.exclude_patterns"] = { cfg.ripgrep.exclude_patterns, "table" },
    })
  end
  ```
  Uses Neovim's built-in `vim.validate` which throws clear error messages like:
  `"window.position: expected 'float' or 'split', got 'left'"`

## Developer Experience

- [x] Add .luarc.json for Lua language server configuration with proper settings
- [x] Add .stylua.toml for consistent code formatting (folke uses stylua)
- [x] Add .editorconfig file for consistent editor settings across contributors
- [x] Add .gitignore patterns for common Neovim plugin development files
- [x] Add Makefile or similar for common development tasks (format, lint, test)
- [x] Consider adding type annotations using lua-language-server annotations — added `---@class` / `---@param` / `---@return` for `search-tree.Config`, `search-tree.Match`, `search-tree.DirNode`, `search-tree.FileNode`, `search-tree.Error`, and the public surface of `init.lua` / `config.lua` / `search.lua` / `tree.lua`

## Plugin Integration

- [x] Add lazy.nvim plugin spec — documented full spec in README using `cmd`/`keys`/`opts`. No plugin spec file shipped; lazy.nvim users author their own spec, which is the convention
- [x] Add lazy loading hints in README — new "Lazy loading" section explains `cmd`, `keys`, and `event = "VeryLazy"` triggers and what loads when

## Error Handling & Logging

- [x] Improve error handling — added `search-tree.errors` module with typed `search-tree.Error` (`kind`/`message`/`details`) and `errors.format()`. `search.search_async` now emits `ripgrep_missing`, `ripgrep_failed`, `job_start_failed`, `invalid_args` kinds instead of bare strings
- [x] Add optional debug mode configuration option — new `debug = false` config option routed through `search-tree.log` (`log.debug`, `log.info`, `log.warn`, `log.error`); debug messages only fire when `config.debug` is true

## CI/CD & Quality

- [x] Add GitHub Actions workflow for CI — `.github/workflows/ci.yml` runs `stylua --check lua/` and `lua-language-server --check lua/` on push and PRs

## Documentation

- [x] Review and improve command naming — audited: `:SearchTree` (PascalCase user command, standard Neovim convention), `search-tree` (kebab-case module/health name, standard Lua plugin convention). Already consistent; no rename needed
- [x] Consider adding a CHANGELOG.md for version tracking — `CHANGELOG.md` already present and follows Keep a Changelog format with an `[Unreleased]` section in active use
