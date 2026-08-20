---@class search-tree
---@field config search-tree.Config Read-only view of the active configuration. Set via `setup()`.
local M = {}

local config = require("search-tree.config")
local log = require("search-tree.log")

M.version = "1.0.0"

-- Read-only proxy to config.options so callers can do `require("search-tree").config.window.width`.
M.config = setmetatable({}, {
  __index = function(_, key)
    return config.options[key]
  end,
  __newindex = function()
    error("use search-tree.setup() to change configuration")
  end,
})

-- Keymap registered by the previous setup() call, so re-running setup with a
-- different (or no) keymap doesn't leak the old binding.
local registered_keymap = nil

---Initialize the plugin. Safe to call multiple times — each call re-merges
---the user options onto fresh defaults.
---@param opts? table  User overrides; see `search-tree.Config`.
function M.setup(opts)
  config.setup(opts)

  if registered_keymap and registered_keymap ~= config.options.keymap then
    pcall(vim.keymap.del, "n", registered_keymap)
    registered_keymap = nil
  end

  if config.options.keymap then
    vim.keymap.set("n", config.options.keymap, function()
      M.search()
    end, { desc = "Search Tree" })
    registered_keymap = config.options.keymap
  end

  vim.api.nvim_create_user_command("SearchTree", function(cmd_opts)
    local term = cmd_opts.args
    if term == "" then
      M.search()
    else
      M.search(term)
    end
  end, { nargs = "?", desc = "Search and display results in tree view" })

  log.debug("setup complete; debug mode active")
end

---Open the search UI. With a term, the search runs immediately; without one,
---the input prompt opens (and searches live as you type in float mode).
---@param term? string
function M.search(term)
  local ui = require("search-tree.ui")

  if not term or term == "" then
    ui.open_input(config.options)
    return
  end

  ui.open_search(config.options, term)
end

return M
