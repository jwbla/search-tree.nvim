local tree = require("search-tree.tree")

local function match(file, line)
  return { file = file, line = line, column = 1, text = "x" }
end

it("build_tree groups matches by directory and file with counts", function()
  local root = tree.build_tree({
    match("a.txt", 1),
    match("sub/b.txt", 2),
    match("sub/b.txt", 3),
    match("sub/deep/c.txt", 1),
  })

  eq(root.count, 4)
  eq(root.files["a.txt"].count, 1)
  eq(root.dirs["sub"].count, 3)
  eq(root.dirs["sub"].files["b.txt"].count, 2)
  eq(root.dirs["sub"].dirs["deep"].count, 1)
  eq(root.dirs["sub"].dirs["deep"].files["c.txt"].path, "sub/deep/c.txt")
end)

it("sort_tree orders dirs and files alphabetically", function()
  local root = tree.build_tree({
    match("zeta/x.txt", 1),
    match("alpha/y.txt", 1),
    match("m.txt", 1),
    match("b.txt", 1),
  })
  tree.sort_tree(root)

  eq(root.sorted_dirs[1].name, "alpha")
  eq(root.sorted_dirs[2].name, "zeta")
  eq(root.sorted_files[1].name, "b.txt")
  eq(root.sorted_files[2].name, "m.txt")
end)

it("build_tree with no results yields an empty root", function()
  local root = tree.build_tree({})
  eq(root.count, 0)
  tree.sort_tree(root)
  eq(#root.sorted_dirs, 0)
  eq(#root.sorted_files, 0)
end)
