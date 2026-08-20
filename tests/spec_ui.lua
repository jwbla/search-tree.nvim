local fixtures = require("tests.fixtures")
local st = require("search-tree")
local ui = require("search-tree.ui")

local function find_win_by_title(title)
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local cfg = vim.api.nvim_win_get_config(w)
    if cfg and cfg.title then
      local text = ""
      for _, chunk in ipairs(cfg.title) do
        text = text .. chunk[1]
      end
      if text == title then
        return w
      end
    end
  end
end

local function buf_text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

local function find_row(buf, needle)
  for i, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if l:find(needle, 1, true) then
      return i
    end
  end
end

it("open_search renders the tree, expands a file, and jumps to the match", function()
  vim.cmd.cd(fixtures.project())
  st.setup({})

  local home_win = vim.api.nvim_get_current_win()
  st.search("needle")

  local results_win
  vim.wait(3000, function()
    results_win = find_win_by_title(" Results (3) ")
    return results_win ~= nil
  end, 20)
  ok(results_win, "results window with count never appeared")
  local results_buf = vim.api.nvim_win_get_buf(results_win)

  -- expand a.txt and jump to its match
  local row = find_row(results_buf, "a.txt (1)")
  ok(row, "a.txt line not rendered:\n" .. buf_text(results_buf))
  vim.api.nvim_win_set_cursor(results_win, { row, 0 })
  ui.toggle_expansion()

  local match_row = find_row(results_buf, "1:3: a needle in a haystack")
  ok(match_row, "match line not rendered after expand:\n" .. buf_text(results_buf))
  vim.api.nvim_win_set_cursor(results_win, { match_row, 0 })
  ui.jump_to_match()

  ok(vim.api.nvim_buf_get_name(0):find("a.txt", 1, true), "did not open a.txt")
  eq(vim.api.nvim_win_get_cursor(0), { 1, 2 })
  ok(not find_win_by_title(" Results (3) "), "float UI should close on jump")
  eq(vim.api.nvim_get_current_win(), home_win, "focus should return to the original window")
end)

it("live search: typing triggers a debounced streaming search", function()
  vim.cmd.cd(fixtures.project())
  st.setup({ live = { enabled = true, debounce_ms = 20, min_chars = 2, max_results = 2000 } })

  st.search() -- open the input UI
  local input_win = find_win_by_title(" Search ")
  ok(input_win, "search input window not found")
  local input_buf = vim.api.nvim_win_get_buf(input_win)

  vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { "needle" })
  vim.api.nvim_exec_autocmds("TextChangedI", { buffer = input_buf })

  local results_win
  vim.wait(3000, function()
    results_win = find_win_by_title(" Results (3) ")
    return results_win ~= nil
  end, 20)
  ok(results_win, "live search never rendered results")

  -- shrinking below min_chars clears results and shows a hint
  vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { "n" })
  vim.api.nvim_exec_autocmds("TextChangedI", { buffer = input_buf })
  local results_buf = vim.api.nvim_win_get_buf(results_win)
  local hinted = vim.wait(2000, function()
    return buf_text(results_buf):find("Type at least", 1, true) ~= nil
  end, 20)
  ok(hinted, "min_chars hint not shown: " .. buf_text(results_buf))

  ui.close()
end)

it("live search caps results at live.max_results", function()
  vim.cmd.cd(fixtures.project())
  st.setup({ live = { enabled = true, debounce_ms = 20, min_chars = 2, max_results = 2 } })

  st.search("needle")

  local capped_win
  vim.wait(3000, function()
    capped_win = find_win_by_title(" Results (2+, capped) ")
    return capped_win ~= nil
  end, 20)
  ok(capped_win, "capped title never appeared")

  ui.close()
  st.setup({})
end)

it("close cancels pending work and cleans up all windows", function()
  vim.cmd.cd(fixtures.project())
  st.setup({})
  local before = #vim.api.nvim_list_wins()
  st.search("needle")
  ui.close()
  eq(#vim.api.nvim_list_wins(), before, "windows leaked after close")
  ui.close() -- double close must be safe
end)
