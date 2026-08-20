-- Bootstrap so `:SearchTree` works even before setup() is called.
-- setup() re-registers the same command (a no-op overwrite) and adds the
-- optional global keymap.
if vim.g.loaded_search_tree then
  return
end
vim.g.loaded_search_tree = 1

vim.api.nvim_create_user_command("SearchTree", function(cmd_opts)
  local term = cmd_opts.args
  require("search-tree").search(term ~= "" and term or nil)
end, { nargs = "?", desc = "Search and display results in tree view" })
