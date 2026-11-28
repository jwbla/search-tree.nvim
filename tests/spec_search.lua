local search = require("search-tree.search")
local fixtures = require("tests.fixtures")

it("parse_line parses a vimgrep line and strips ./ prefix", function()
  eq(search.parse_line("./lua/foo.lua:12:3:  local x = 1  "), {
    file = "lua/foo.lua",
    line = 12,
    column = 3,
    text = "local x = 1",
  })
end)

it("parse_line keeps colons inside the match text", function()
  eq(search.parse_line("a.txt:1:2:see 10:20: note"), {
    file = "a.txt",
    line = 1,
    column = 2,
    text = "see 10:20: note",
  })
end)

it("parse_line handles Windows drive paths", function()
  local m = search.parse_line("C:\\proj\\a.lua:5:2:text")
  eq(m and m.file, "C:\\proj\\a.lua")
  eq(m and m.line, 5)
end)

it("parse_line rejects malformed lines", function()
  eq(search.parse_line("garbage without positions"), nil)
  eq(search.parse_line(":1:2:no file"), nil)
  eq(search.parse_line(""), nil)
end)

it("build_cmd protects terms that look like flags", function()
  local cmd = search._build_cmd("--help", {})
  local joined = table.concat(cmd, " ")
  ok(joined:find("%-e %-%-help"), "expected '-e --help' in: " .. joined)
end)

it("build_cmd line-buffers rg output only for streaming searches", function()
  local live = search._build_cmd("term", {}, true)
  ok(vim.tbl_contains(live, "--line-buffered"), "missing --line-buffered in: " .. table.concat(live, " "))
  local batch = search._build_cmd("term", {})
  ok(not vim.tbl_contains(batch, "--line-buffered"), "batch search should not line-buffer")
end)

it("build_cmd converts trailing /* globs and honors options", function()
  local cmd = search._build_cmd("term", {
    case_sensitive = true,
    file_types = "lua",
    exclude_patterns = { "**/libs/*" },
    include_patterns = { "*.lua" },
  })
  local joined = table.concat(cmd, " ")
  ok(not joined:find("--ignore-case", 1, true), "case_sensitive should drop --ignore-case")
  ok(joined:find("--type lua", 1, true), "missing --type")
  ok(joined:find("!**/libs/**", 1, true), "exclude glob not converted: " .. joined)
  ok(joined:find("--glob *.lua", 1, true), "missing include glob")
end)

it("search_async finds matches in a fixture project", function()
  local dir = fixtures.project()
  local got_results, got_err
  search.search_async("needle", { cwd = dir }, function(results, err)
    got_results, got_err = results, err or false
  end)
  vim.wait(3000, function()
    return got_err ~= nil
  end, 10)
  eq(got_err, false)
  eq(#got_results, 3)
end)

it("search_async reports zero matches without error", function()
  local dir = fixtures.project()
  local got_results, got_err
  search.search_async("zzz_no_such_thing", { cwd = dir }, function(results, err)
    got_results, got_err = results, err or false
  end)
  vim.wait(3000, function()
    return got_err ~= nil
  end, 10)
  eq(got_err, false)
  eq(#got_results, 0)
end)

it("search_async rejects an empty term with a typed error", function()
  local got_err
  search.search_async("", {}, function(_, err)
    got_err = err
  end)
  ok(got_err and got_err.kind == "invalid_args", "expected invalid_args error")
end)
