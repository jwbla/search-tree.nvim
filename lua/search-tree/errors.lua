---Typed error values returned by search-tree internals.
---
---Each error has a stable `kind` (string code) plus a human-readable `message`
---and optional `details`. Callers can branch on `err.kind` for programmatic
---handling and surface `err.message` to the user.
---@class search-tree.Error
---@field kind search-tree.ErrorKind
---@field message string
---@field details? string

---@alias search-tree.ErrorKind
---| "ripgrep_missing"   # `rg` not in PATH
---| "ripgrep_failed"    # rg exited non-zero for a reason other than "no matches"
---| "job_start_failed"  # vim.fn.jobstart returned a non-positive id
---| "invalid_args"      # bad arguments supplied to a public function
---| "parse_error"       # ripgrep output couldn't be parsed

local M = {}

---Build a typed error.
---@param kind search-tree.ErrorKind
---@param message string
---@param details? string
---@return search-tree.Error
function M.new(kind, message, details)
  return { kind = kind, message = message, details = details }
end

---Format a search-tree.Error (or plain string) for user display.
---@param err search-tree.Error|string
---@return string
function M.format(err)
  if type(err) == "string" then
    return err
  end
  if err.details and err.details ~= "" then
    return err.message .. " (" .. err.details .. ")"
  end
  return err.message
end

return M
