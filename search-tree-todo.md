# TODO

Items to improve search-tree.nvim to match folke's plugin standards.

## High Priority

- [x] Remove excessive debug vim.notify calls - replace with optional debug logging or remove entirely (reduced from 27 to 6 essential notifications)
- [ ] Implement `:checkhealth search-tree` command to check ripgrep availability and configuration
- [ ] Refactor config handling to use opts pattern - keep default_config immutable and merge opts properly
- [ ] Add M.config getter function to allow accessing config after setup (common pattern in folke plugins)
- [ ] Add validation for configuration options (e.g., validate position is float/split, width/height are 0-1)

## Developer Experience

- [ ] Add .luarc.json for Lua language server configuration with proper settings
- [ ] Add .stylua.toml for consistent code formatting (folke uses stylua)
- [ ] Add .editorconfig file for consistent editor settings across contributors
- [ ] Add .gitignore patterns for common Neovim plugin development files
- [ ] Add Makefile or similar for common development tasks (format, lint, test)
- [ ] Consider adding type annotations using lua-language-server annotations (---@type, ---@param, etc.)

## Plugin Integration

- [ ] Add lazy.nvim plugin spec file (lua/search-tree/plugin.lua or similar) for better lazy loading support
- [ ] Add lazy loading hints in README (when plugin loads, what triggers it)

## Error Handling & Logging

- [ ] Improve error handling - add proper error types and more informative error messages
- [ ] Add optional debug mode configuration option to enable/disable verbose logging

## CI/CD & Quality

- [ ] Add GitHub Actions workflow for CI (linting, formatting checks)

## Documentation

- [ ] Review and improve command naming - ensure consistency (SearchTree vs search-tree naming)
- [ ] Consider adding a CHANGELOG.md for version tracking

