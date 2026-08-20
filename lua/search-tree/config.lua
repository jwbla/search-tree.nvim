---@class search-tree.WindowConfig
---@field position "float"|"split"  Window display mode.
---@field width number              Fraction of screen width (0..1).
---@field height number             Fraction of screen height (0..1).
---@field split_position "left"|"right"  Side for split mode.

---@class search-tree.RipgrepConfig
---@field case_sensitive boolean
---@field file_types string|nil       Ripgrep `--type` value, e.g. "lua".
---@field exclude_patterns string[]   Glob blacklist (e.g. {"**/libs/*"}).
---@field include_patterns string[]   Glob whitelist (e.g. {"*.lua"}).

---@class search-tree.KeymapsConfig
---@field next_pane string
---@field prev_pane string

---@class search-tree.LiveConfig
---@field enabled boolean      Search as you type in the float UI (results stream in live).
---@field debounce_ms integer  Idle time after the last keystroke before searching.
---@field min_chars integer    Minimum query length before a live search fires.
---@field max_results integer  Cap on collected matches; the search is stopped early at the cap.

---@class search-tree.Config
---@field keymap string|false               Global keymap for `:SearchTree` (false = disabled).
---@field rainbow_tree boolean              Color tree characters by depth.
---@field debug boolean                     Enable verbose logging via `search-tree.log`.
---@field keymaps search-tree.KeymapsConfig
---@field live search-tree.LiveConfig
---@field window search-tree.WindowConfig
---@field ripgrep search-tree.RipgrepConfig

local M = {}

---@type search-tree.Config
local defaults = {
  keymap = false,
  rainbow_tree = false,
  debug = false,
  keymaps = {
    next_pane = "<Tab>",
    prev_pane = "<S-Tab>",
  },
  live = {
    enabled = true,
    debounce_ms = 120,
    min_chars = 2,
    max_results = 2000,
  },
  window = {
    position = "float",
    width = 0.8,
    height = 0.8,
    split_position = "right",
  },
  ripgrep = {
    case_sensitive = false,
    file_types = nil,
    exclude_patterns = {},
    include_patterns = {},
  },
}

---@type search-tree.Config
M.options = vim.deepcopy(defaults)

---@param cfg search-tree.Config
local function validate(cfg)
  vim.validate({
    ["debug"] = { cfg.debug, "boolean" },
    ["window.position"] = {
      cfg.window.position,
      function(v)
        return v == "float" or v == "split"
      end,
      "'float' or 'split'",
    },
    ["window.width"] = {
      cfg.window.width,
      function(v)
        return type(v) == "number" and v > 0 and v <= 1
      end,
      "number between 0 and 1",
    },
    ["window.height"] = {
      cfg.window.height,
      function(v)
        return type(v) == "number" and v > 0 and v <= 1
      end,
      "number between 0 and 1",
    },
    ["window.split_position"] = {
      cfg.window.split_position,
      function(v)
        return v == "left" or v == "right"
      end,
      "'left' or 'right'",
    },
    ["ripgrep.case_sensitive"] = { cfg.ripgrep.case_sensitive, "boolean" },
    ["ripgrep.exclude_patterns"] = { cfg.ripgrep.exclude_patterns, "table" },
    ["ripgrep.include_patterns"] = { cfg.ripgrep.include_patterns, "table" },
    ["keymaps.next_pane"] = { cfg.keymaps.next_pane, "string" },
    ["keymaps.prev_pane"] = { cfg.keymaps.prev_pane, "string" },
    ["live.enabled"] = { cfg.live.enabled, "boolean" },
    ["live.debounce_ms"] = {
      cfg.live.debounce_ms,
      function(v)
        return type(v) == "number" and v >= 0
      end,
      "non-negative number",
    },
    ["live.min_chars"] = {
      cfg.live.min_chars,
      function(v)
        return type(v) == "number" and v >= 1
      end,
      "number >= 1",
    },
    ["live.max_results"] = {
      cfg.live.max_results,
      function(v)
        return type(v) == "number" and v >= 1
      end,
      "number >= 1",
    },
  })
end

---Merge user options on top of fresh defaults and validate.
---@param opts? table
function M.setup(opts)
  opts = opts or {}
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts)
  validate(M.options)
end

return M
