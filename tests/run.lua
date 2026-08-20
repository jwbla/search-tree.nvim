-- Minimal dependency-free test harness.
-- Run with:  nvim --headless -l tests/run.lua   (or `make test`)

local this_file = debug.getinfo(1, "S").source:sub(2)
local root = vim.fs.dirname(vim.fs.dirname(this_file))

vim.opt.runtimepath:prepend(root)
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. root .. "/?.lua;" .. package.path

local passed, failed = 0, 0

---Run a single test case.
---@param name string
---@param fn fun()
function _G.it(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    print("  ok    " .. name)
  else
    failed = failed + 1
    print("  FAIL  " .. name)
    print("        " .. tostring(err):gsub("\n", "\n        "))
  end
end

---Assert deep equality: eq(got, expected).
function _G.eq(got, expected, msg)
  if not vim.deep_equal(got, expected) then
    error((msg or "values differ") .. "\nexpected: " .. vim.inspect(expected) .. "\ngot:      " .. vim.inspect(got), 2)
  end
end

---Assert truthiness with a message.
function _G.ok(value, msg)
  if not value then
    error(msg or "expected truthy value", 2)
  end
end

local specs = {
  "tests.spec_search",
  "tests.spec_tree",
  "tests.spec_render",
  "tests.spec_config",
  "tests.spec_live",
  "tests.spec_ui",
}

for _, spec in ipairs(specs) do
  print(spec)
  local ok_load, err = pcall(require, spec)
  if not ok_load then
    failed = failed + 1
    print("  FAIL  (spec did not load)")
    print("        " .. tostring(err))
  end
end

print(string.format("\n%d passed, %d failed", passed, failed))
os.exit(failed > 0 and 1 or 0)
