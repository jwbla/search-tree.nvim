local tree = require("search-tree.tree")
local render = require("search-tree.render")

local function build(matches)
  local root = tree.build_tree(matches)
  return tree.sort_tree(root)
end

it("render_tree renders dirs, files, and counts", function()
  local root = build({
    { file = "sub/b.txt", line = 2, column = 1, text = "needle two" },
    { file = "a.txt", line = 1, column = 3, text = "a needle" },
  })
  local lines, _, line_map = render.render_tree(root, {}, {}, {})

  ok(#lines >= 3, "expected at least dir + 2 file lines")
  ok(lines[1]:find("sub (1)", 1, true), "dir line missing count: " .. lines[1])
  eq(line_map[1].type, "directory")

  local found_file = false
  for i, l in ipairs(lines) do
    if l:find("a.txt (1)", 1, true) then
      found_file = true
      eq(line_map[i].type, "file")
      eq(line_map[i].path, "a.txt")
    end
  end
  ok(found_file, "root-level file line not rendered")
end)

it("render_tree renders match lines for expanded files", function()
  local root = build({
    { file = "a.txt", line = 7, column = 4, text = "hello needle" },
  })
  local lines, _, line_map = render.render_tree(root, { ["a.txt"] = true }, {}, {})

  local found = false
  for i, l in ipairs(lines) do
    if l:find("7:4: hello needle", 1, true) then
      found = true
      eq(line_map[i].type, "match")
      eq(line_map[i].line, 7)
      eq(line_map[i].column, 4)
    end
  end
  ok(found, "match line not rendered:\n" .. table.concat(lines, "\n"))
end)

it("truncates long match text at a UTF-8 boundary", function()
  -- 96 ascii chars then multibyte chars spanning the 97-byte cut point
  local text = string.rep("a", 96) .. string.rep("é", 10)
  local root = build({
    { file = "a.txt", line = 1, column = 1, text = text },
  })
  local lines = render.render_tree(root, { ["a.txt"] = true }, {}, {})

  local match_line
  for _, l in ipairs(lines) do
    if l:find("1:1:", 1, true) then
      match_line = l
    end
  end
  ok(match_line, "match line not rendered")
  ok(match_line:find("%.%.%.$"), "expected truncation ellipsis")
  -- validity check: str_utfindex errors on invalid UTF-8
  local valid = pcall(vim.str_utfindex, match_line, #match_line)
  ok(valid, "truncation produced invalid UTF-8")
end)

it("collapsed directories render no children", function()
  local root = build({
    { file = "sub/b.txt", line = 1, column = 1, text = "x" },
  })
  local lines = render.render_tree(root, {}, { ["sub"] = false }, {})
  eq(#lines, 1)
  ok(lines[1]:find("sub", 1, true), "collapsed dir line missing")
end)
