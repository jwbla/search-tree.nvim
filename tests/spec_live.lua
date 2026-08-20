local search = require("search-tree.search")
local fixtures = require("tests.fixtures")

it("search_live streams matches in batches and completes once", function()
  local dir = fixtures.project()
  local received = {}
  local batch_calls = 0
  local done_calls = 0
  local done_total, done_err

  local handle = search.search_live("needle", { cwd = dir }, {
    on_batch = function(matches)
      batch_calls = batch_calls + 1
      vim.list_extend(received, matches)
    end,
    on_done = function(err, total)
      done_calls = done_calls + 1
      done_err, done_total = err, total
    end,
  })
  ok(handle, "expected a live handle")

  vim.wait(3000, function()
    return done_calls > 0
  end, 10)

  eq(done_err, nil)
  eq(done_total, 3)
  eq(#received, 3)
  ok(batch_calls >= 1, "expected at least one batch")
  eq(done_calls, 1, "on_done must fire exactly once")
  eq(handle.is_active(), false)
end)

it("search_live reports zero matches without error", function()
  local dir = fixtures.project()
  local done_total, done_err
  search.search_live("zzz_nothing_here", { cwd = dir }, {
    on_batch = function() end,
    on_done = function(err, total)
      done_err, done_total = err or false, total
    end,
  })
  vim.wait(3000, function()
    return done_total ~= nil
  end, 10)
  eq(done_err, false)
  eq(done_total, 0)
end)

it("cancel suppresses all callbacks", function()
  local dir = fixtures.project()
  local got_batch, got_done = false, false
  local handle = search.search_live("needle", { cwd = dir }, {
    on_batch = function()
      got_batch = true
    end,
    on_done = function()
      got_done = true
    end,
  })
  ok(handle)
  handle.cancel()
  eq(handle.is_active(), false)

  vim.wait(500)
  eq(got_batch, false, "on_batch fired after cancel")
  eq(got_done, false, "on_done fired after cancel")
end)

it("cancel kills the ripgrep process (no strays)", function()
  if vim.fn.executable("pgrep") ~= 1 then
    return -- can't verify on this system; behavior covered by the test above
  end

  -- A corpus big enough that rg is still running when we cancel
  local term = "zqx_cancel_probe_term"
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local line = term .. " padding padding padding padding"
  local body = {}
  for _ = 1, 500 do
    table.insert(body, line)
  end
  for i = 1, 300 do
    vim.fn.writefile(body, string.format("%s/f%03d.txt", dir, i))
  end

  local handle = search.search_live(term, { cwd = dir }, {
    on_batch = function() end,
    on_done = function() end,
  })
  ok(handle)
  vim.wait(30)
  handle.cancel()
  vim.wait(500)

  local out = vim.fn.system("pgrep -f " .. term)
  eq(vim.trim(out), "", "ripgrep process survived cancel")
  vim.fn.delete(dir, "rf")
end)

it("cancelling search A then starting search B keeps results clean", function()
  local dir = fixtures.project()

  local a_events_after_b = 0
  local b_results, b_done = {}, false
  local b_started = false

  local a = search.search_live("needle", { cwd = dir }, {
    on_batch = function()
      if b_started then
        a_events_after_b = a_events_after_b + 1
      end
    end,
    on_done = function()
      if b_started then
        a_events_after_b = a_events_after_b + 1
      end
    end,
  })
  ok(a)
  a.cancel()
  b_started = true

  search.search_live("haystack", { cwd = dir }, {
    on_batch = function(matches)
      vim.list_extend(b_results, matches)
    end,
    on_done = function()
      b_done = true
    end,
  })

  vim.wait(3000, function()
    return b_done
  end, 10)

  eq(a_events_after_b, 0, "cancelled search leaked callbacks into the new search")
  eq(#b_results, 1)
  eq(b_results[1].file, "a.txt")
end)
