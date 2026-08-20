---@class search-tree.tree
local M = {}

---A file node in the search tree.
---@class search-tree.FileNode
---@field name string
---@field path string
---@field count integer                 Number of matches in this file.
---@field matches search-tree.Match[]

---A directory node in the search tree.
---@class search-tree.DirNode
---@field name string
---@field path string
---@field count integer                                                    Recursive match count.
---@field dirs table<string, search-tree.DirNode>                          Children by name (unsorted).
---@field files table<string, search-tree.FileNode>                        Files by name (unsorted).
---@field sorted_dirs? {name: string, node: search-tree.DirNode}[]         Populated by `sort_tree`.
---@field sorted_files? {name: string, node: search-tree.FileNode}[]       Populated by `sort_tree`.

---@param tree search-tree.DirNode
---@param path_parts string[]
---@param is_file boolean
---@return search-tree.DirNode|search-tree.FileNode
local function get_or_create_node(tree, path_parts, is_file)
  local current = tree

  for i, part in ipairs(path_parts) do
    local is_last = i == #path_parts

    if is_last and is_file then
      -- This is the filename, create file node
      if not current.files then
        current.files = {}
      end
      if not current.files[part] then
        current.files[part] = {
          name = part,
          path = table.concat(path_parts, "/"),
          count = 0,
          matches = {},
        }
      end
      return current.files[part]
    else
      -- This is a directory, create or get directory node
      if not current.dirs then
        current.dirs = {}
      end
      if not current.dirs[part] then
        current.dirs[part] = {
          name = part,
          path = table.concat(path_parts, "/", 1, i),
          count = 0,
          dirs = {},
          files = {},
        }
      end
      current = current.dirs[part]
    end
  end

  return current
end

-- Recursively calculate counts for a directory node
local function calculate_counts(node)
  node.count = 0

  -- Count files
  if node.files then
    for _, file in pairs(node.files) do
      node.count = node.count + file.count
    end
  end

  -- Count subdirectories (recursively)
  if node.dirs then
    for _, dir in pairs(node.dirs) do
      calculate_counts(dir)
      node.count = node.count + dir.count
    end
  end
end

---Build a hierarchical tree from flat search results.
---@param results search-tree.Match[]
---@return search-tree.DirNode root
function M.build_tree(results)
  local root = {
    name = ".",
    path = ".",
    count = 0,
    dirs = {},
    files = {},
  }

  for _, match in ipairs(results) do
    local file = match.file
    local parts = vim.split(file, "/", { plain = true })

    -- Get or create the file node
    local file_node = get_or_create_node(root, parts, true)

    -- Add match to file
    table.insert(file_node.matches, match)
    file_node.count = file_node.count + 1
  end

  -- Calculate counts for all directories
  calculate_counts(root)

  return root
end

-- Recursively sort a node's children
local function sort_node(node)
  -- Sort directories
  if node.dirs then
    local sorted_dirs = {}
    for name, dir in pairs(node.dirs) do
      sort_node(dir) -- Recursively sort subdirectories
      table.insert(sorted_dirs, { name = name, node = dir })
    end
    table.sort(sorted_dirs, function(a, b)
      return a.name < b.name
    end)
    node.sorted_dirs = sorted_dirs
  end

  -- Sort files
  if node.files then
    local sorted_files = {}
    for name, file in pairs(node.files) do
      table.insert(sorted_files, { name = name, node = file })
    end
    table.sort(sorted_files, function(a, b)
      return a.name < b.name
    end)
    node.sorted_files = sorted_files
  end
end

---Sort the tree's directories and files alphabetically in place; returns the
---same root node (populated with `sorted_dirs` / `sorted_files`).
---@param root search-tree.DirNode
---@return search-tree.DirNode root
function M.sort_tree(root)
  sort_node(root)

  -- Return as array format for compatibility with renderer
  -- The root itself is the tree, but we need to handle the case where
  -- root has dirs/files directly
  if root.dirs and #root.sorted_dirs > 0 then
    return root
  elseif root.files and #root.sorted_files > 0 then
    return root
  else
    -- Empty tree
    return root
  end
end

return M
