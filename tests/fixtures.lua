-- Shared fixture: a temp directory with known searchable content.
local M = {}

local dir = nil

---Create (once) and return a temp project with 3 "needle" matches:
---  a.txt:1, sub/b.txt:2, sub/b.txt:3
function M.project()
  if dir then
    return dir
  end
  dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/sub", "p")
  vim.fn.writefile({ "a needle in a haystack", "plain line" }, dir .. "/a.txt")
  vim.fn.writefile({ "nothing here", "needle two", "needle three" }, dir .. "/sub/b.txt")
  vim.fn.writefile({ "no matches at all" }, dir .. "/sub/c.txt")
  return dir
end

return M
