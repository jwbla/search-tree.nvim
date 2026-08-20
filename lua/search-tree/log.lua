---@class search-tree.log
local M = {}

local PREFIX = "[search-tree] "

local function notify(msg, level)
  vim.schedule(function()
    vim.notify(PREFIX .. msg, level)
  end)
end

---Emit a debug message (only when `config.debug` is true).
---@param msg string
function M.debug(msg)
  local ok, config = pcall(require, "search-tree.config")
  if not ok or not config.options or not config.options.debug then
    return
  end
  notify(msg, vim.log.levels.DEBUG)
end

---Emit an info-level message.
---@param msg string
function M.info(msg)
  notify(msg, vim.log.levels.INFO)
end

---Emit a warning message.
---@param msg string
function M.warn(msg)
  notify(msg, vim.log.levels.WARN)
end

---Emit an error message.
---@param msg string
function M.error(msg)
  notify(msg, vim.log.levels.ERROR)
end

return M
