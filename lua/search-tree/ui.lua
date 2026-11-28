local M = {}

local errors = require("search-tree.errors")
local log = require("search-tree.log")

local uv = vim.uv or vim.loop

local state = {
  buf = nil,
  win = nil,
  input_buf = nil,
  input_win = nil,
  exclude_buf = nil,
  exclude_win = nil,
  include_buf = nil,
  include_win = nil,
  preview_buf = nil,
  preview_win = nil,
  preview_path = nil,
  preview_placeholder = false,
  tree_data = nil,
  expanded_files = {},
  expanded_dirs = {},
  line_map = {},
  search_term = "",
  exclude_text = "",
  include_text = "",
  config = {},
  previous_win = nil,
  updating = false,
  closing = false,
  -- live search plumbing
  results = {},
  truncated = false,
  search_gen = 0,
  live_handle = nil,
  debounce_timer = nil,
  last_search_key = nil,
  -- "searching" indicator: spinner in the results title while rg runs
  searching = false,
  spinner_timer = nil,
  spinner_frame = 1,
}

local preview_ns = vim.api.nvim_create_namespace("search_tree_preview")
local selection_ns = vim.api.nvim_create_namespace("search_tree_selection")
local results_ns = vim.api.nvim_create_namespace("search_tree_results")
local saved_guicursor = nil

-- Preview refuses to load files larger than this (avoids freezing the UI)
local MAX_PREVIEW_BYTES = 2 * 1024 * 1024

-- Forward declarations
local create_float_layout
local update_preview
local focus_input
local focus_exclude
local focus_include
local focus_results
local execute_search
local schedule_live_search
local run_live_search

------------------------------------------------------------------------
-- Selection highlight (telescope-style extmarks, no cursor)
------------------------------------------------------------------------
local function update_selection()
  if not state.buf or not vim.api.nvim_buf_is_valid(state.buf) then
    return
  end
  if not state.win or not vim.api.nvim_win_is_valid(state.win) then
    return
  end
  local ok, cursor = pcall(vim.api.nvim_win_get_cursor, state.win)
  if not ok then
    return
  end
  local row = cursor[1] - 1
  vim.api.nvim_buf_clear_namespace(state.buf, selection_ns, 0, -1)
  pcall(vim.api.nvim_buf_set_extmark, state.buf, selection_ns, row, 0, {
    end_line = row + 1,
    hl_group = "Visual",
    hl_eol = true,
    priority = 200,
  })
end

local function hide_cursor()
  if not saved_guicursor then
    saved_guicursor = vim.o.guicursor
  end
  vim.o.guicursor = "a:SearchTreeHiddenCursor"
end

local function restore_cursor()
  if saved_guicursor then
    vim.o.guicursor = saved_guicursor
    saved_guicursor = nil
  end
end

------------------------------------------------------------------------
-- Live search plumbing: debounce + cancellation
------------------------------------------------------------------------
local function live_config()
  return (state.config and state.config.live) or {}
end

local function stop_debounce()
  local t = state.debounce_timer
  state.debounce_timer = nil
  if t then
    t:stop()
    if not t:is_closing() then
      t:close()
    end
  end
end

local function set_results_title(title)
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    pcall(vim.api.nvim_win_set_config, state.win, { title = title, title_pos = "center" })
  end
end

------------------------------------------------------------------------
-- Searching indicator
------------------------------------------------------------------------
-- While ripgrep runs, the results title shows a spinner and the streamed
-- count so far. On a big repo rg can run for seconds before (or without)
-- producing a match, and without this the UI looks frozen.
local SPINNER_FRAMES = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local SPINNER_MS = 100

---Title for the results window given the current match count.
---@param count integer
---@return string
local function results_title(count)
  if state.searching then
    local frame = SPINNER_FRAMES[state.spinner_frame] or SPINNER_FRAMES[1]
    return string.format(" %s Searching (%d) ", frame, count)
  end
  if state.truncated then
    return string.format(" Results (%d+, capped) ", count)
  end
  return string.format(" Results (%d) ", count)
end

local function stop_spinner()
  state.searching = false
  local t = state.spinner_timer
  state.spinner_timer = nil
  if t then
    t:stop()
    if not t:is_closing() then
      t:close()
    end
  end
end

local function start_spinner()
  stop_spinner()
  state.searching = true
  state.spinner_frame = 1
  set_results_title(results_title(#state.results))

  local timer = uv.new_timer()
  if not timer then
    return
  end
  state.spinner_timer = timer
  timer:start(
    SPINNER_MS,
    SPINNER_MS,
    vim.schedule_wrap(function()
      if state.spinner_timer ~= timer then
        return
      end
      state.spinner_frame = state.spinner_frame % #SPINNER_FRAMES + 1
      set_results_title(results_title(#state.results))
    end)
  )
end

-- Kill any in-flight ripgrep and invalidate its queued callbacks. This is
-- the single choke point that guarantees no stray rg processes: it runs
-- before every new search and on close.
local function cancel_search()
  stop_debounce()
  stop_spinner()
  if state.live_handle then
    state.live_handle.cancel()
    state.live_handle = nil
  end
  state.search_gen = state.search_gen + 1
end

------------------------------------------------------------------------
-- Close
------------------------------------------------------------------------
function M.close()
  if state.closing then
    return
  end
  state.closing = true

  cancel_search()
  restore_cursor()
  pcall(vim.api.nvim_del_augroup_by_name, "SearchTree")

  for _, key in ipairs({ "include_win", "exclude_win", "input_win", "preview_win", "win" }) do
    local w = state[key]
    if w and vim.api.nvim_win_is_valid(w) then
      pcall(vim.api.nvim_win_close, w, true)
    end
    state[key] = nil
  end

  for _, key in ipairs({ "include_buf", "exclude_buf", "input_buf", "preview_buf", "buf" }) do
    local b = state[key]
    if b and vim.api.nvim_buf_is_valid(b) then
      pcall(vim.api.nvim_buf_delete, b, { force = true })
    end
    state[key] = nil
  end

  state.tree_data = nil
  state.expanded_files = {}
  state.expanded_dirs = {}
  state.line_map = {}
  state.results = {}
  state.truncated = false
  state.last_search_key = nil
  state.preview_path = nil
  state.preview_placeholder = false
  state.updating = false

  -- Return focus to where the user was before the UI opened
  if state.previous_win and vim.api.nvim_win_is_valid(state.previous_win) then
    pcall(vim.api.nvim_set_current_win, state.previous_win)
  end
  state.previous_win = nil
  state.closing = false
end

------------------------------------------------------------------------
-- Focus helpers
------------------------------------------------------------------------
focus_input = function()
  if state.input_win and vim.api.nvim_win_is_valid(state.input_win) then
    vim.api.nvim_set_current_win(state.input_win)
    vim.cmd("startinsert!")
  end
end

focus_exclude = function()
  if state.exclude_win and vim.api.nvim_win_is_valid(state.exclude_win) then
    vim.api.nvim_set_current_win(state.exclude_win)
    vim.cmd("startinsert!")
  end
end

focus_include = function()
  if state.include_win and vim.api.nvim_win_is_valid(state.include_win) then
    vim.api.nvim_set_current_win(state.include_win)
    vim.cmd("startinsert!")
  end
end

focus_results = function()
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    vim.cmd("stopinsert")
    vim.api.nvim_set_current_win(state.win)
  end
end

------------------------------------------------------------------------
-- Filter patterns
------------------------------------------------------------------------
local function parse_patterns(text)
  if not text or text == "" then
    return {}
  end
  local patterns = {}
  for pattern in text:gmatch("[^,]+") do
    pattern = pattern:match("^%s*(.-)%s*$")
    if pattern ~= "" then
      table.insert(patterns, pattern)
    end
  end
  return patterns
end

-- Seed the filter bars from configured ripgrep patterns so the dialog text
-- is the single source of truth once the UI is open.
local function seed_filter_text(config)
  local rg = config.ripgrep or {}
  if rg.exclude_patterns and #rg.exclude_patterns > 0 then
    state.exclude_text = table.concat(rg.exclude_patterns, ", ")
  end
  if rg.include_patterns and #rg.include_patterns > 0 then
    state.include_text = table.concat(rg.include_patterns, ", ")
  end
end

local function get_buf_line(buf)
  if buf and vim.api.nvim_buf_is_valid(buf) then
    return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
  end
  return nil
end

------------------------------------------------------------------------
-- Preview
------------------------------------------------------------------------
update_preview = function()
  if state.updating or state.closing then
    return
  end
  if not state.preview_win or not vim.api.nvim_win_is_valid(state.preview_win) then
    return
  end
  if not state.preview_buf or not vim.api.nvim_buf_is_valid(state.preview_buf) then
    return
  end
  if not state.win or not vim.api.nvim_win_is_valid(state.win) then
    return
  end

  local ok, cursor = pcall(vim.api.nvim_win_get_cursor, state.win)
  if not ok then
    return
  end

  local line_num = cursor[1]
  local line_info = state.line_map[line_num]
  if not line_info or not line_info.path then
    return
  end

  if line_info.type == "directory" then
    return
  end

  state.updating = true

  local file_path = line_info.path
  local match_line = nil

  if line_info.type == "match" then
    match_line = line_info.line
  elseif line_info.type == "file" and line_info.node and line_info.node.matches and #line_info.node.matches > 0 then
    match_line = line_info.node.matches[1].line
  end

  if file_path ~= state.preview_path then
    state.preview_path = file_path
    state.preview_placeholder = false

    local file_lines
    local stat = uv.fs_stat(file_path)
    if not stat or stat.type ~= "file" then
      file_lines = { "Cannot preview: " .. file_path }
      state.preview_placeholder = true
    elseif stat.size > MAX_PREVIEW_BYTES then
      file_lines = { string.format("File too large to preview (%.1f MB)", stat.size / 1024 / 1024) }
      state.preview_placeholder = true
    else
      local read_ok, read_lines = pcall(vim.fn.readfile, file_path)
      if not read_ok or not read_lines then
        file_lines = { "Cannot preview: " .. file_path }
        state.preview_placeholder = true
      else
        -- Binary sniff: readfile() represents NUL bytes as newlines inside items
        for i = 1, math.min(#read_lines, 64) do
          if read_lines[i]:find("\n", 1, true) then
            state.preview_placeholder = true
            break
          end
        end
        file_lines = state.preview_placeholder and { "Binary file (no preview)" } or read_lines
      end
    end

    vim.bo[state.preview_buf].modifiable = true
    vim.api.nvim_buf_set_lines(state.preview_buf, 0, -1, false, file_lines)
    vim.bo[state.preview_buf].modifiable = false

    if state.preview_placeholder then
      vim.bo[state.preview_buf].filetype = ""
    else
      local ft_ok, ft = pcall(vim.filetype.match, { filename = file_path })
      if ft_ok and ft then
        vim.bo[state.preview_buf].filetype = ft
      else
        vim.bo[state.preview_buf].filetype = ""
      end
    end

    local filename = vim.fn.fnamemodify(file_path, ":t")
    pcall(vim.api.nvim_win_set_config, state.preview_win, {
      title = " " .. filename .. " ",
      title_pos = "center",
    })
  end

  vim.api.nvim_buf_clear_namespace(state.preview_buf, preview_ns, 0, -1)

  if match_line and not state.preview_placeholder then
    local line_count = vim.api.nvim_buf_line_count(state.preview_buf)
    if match_line <= line_count then
      pcall(vim.api.nvim_buf_set_extmark, state.preview_buf, preview_ns, match_line - 1, 0, {
        end_line = match_line,
        hl_group = "Visual",
        hl_eol = true,
        priority = 200,
      })
      pcall(vim.api.nvim_win_set_cursor, state.preview_win, { match_line, 0 })
      pcall(vim.api.nvim_win_call, state.preview_win, function()
        vim.cmd("normal! zz")
      end)
    end
  end

  state.updating = false
end

------------------------------------------------------------------------
-- Display a message in the results buffer
------------------------------------------------------------------------
local function set_results_message(msg)
  if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
    vim.bo[state.buf].modifiable = true
    vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, { "", "  " .. msg })
    vim.bo[state.buf].modifiable = false
    state.line_map = {}
  else
    -- Split mode before the results window exists: don't swallow the message
    log.info(msg)
  end
end

------------------------------------------------------------------------
-- Keymap setup
------------------------------------------------------------------------
local function submit_search()
  local query = get_buf_line(state.input_buf)
  if query and query ~= "" then
    execute_search(query, { focus = true })
  end
end

-- One keymap set shared by all three prompt bars (search/exclude/include);
-- only the Tab-cycle targets differ.
local function setup_prompt_keymaps(buf, next_focus, prev_focus)
  local opts = { buffer = buf, silent = true, noremap = true }
  local keys = state.config.keymaps or {}
  local next_pane = keys.next_pane or "<Tab>"
  local prev_pane = keys.prev_pane or "<S-Tab>"

  for _, mode in ipairs({ "i", "n" }) do
    vim.keymap.set(mode, "<CR>", submit_search, opts)
    vim.keymap.set(mode, "<Esc>", function()
      vim.cmd("stopinsert")
      M.close()
    end, opts)
    vim.keymap.set(mode, next_pane, next_focus, opts)
    vim.keymap.set(mode, prev_pane, prev_focus, opts)
  end
end

local function setup_results_keymaps()
  local opts = { buffer = state.buf, silent = true, noremap = true }
  local keys = state.config.keymaps or {}
  local next_pane = keys.next_pane or "<Tab>"
  local prev_pane = keys.prev_pane or "<S-Tab>"

  vim.keymap.set("n", "<CR>", function()
    M.jump_to_match()
  end, opts)
  vim.keymap.set("n", "<Space>", function()
    M.toggle_expansion()
  end, opts)
  vim.keymap.set("n", "l", function()
    M.expand()
  end, opts)
  vim.keymap.set("n", "<Right>", function()
    M.expand()
  end, opts)
  vim.keymap.set("n", "h", function()
    M.collapse()
  end, opts)
  vim.keymap.set("n", "<Left>", function()
    M.collapse()
  end, opts)
  vim.keymap.set("n", "q", function()
    M.close()
  end, opts)
  vim.keymap.set("n", "<Esc>", function()
    M.close()
  end, opts)
  vim.keymap.set("n", "o", function()
    M.jump_to_match()
  end, opts)
  vim.keymap.set("n", "a", function()
    M.toggle_all()
  end, opts)
  vim.keymap.set("n", "r", function()
    if state.search_term and state.search_term ~= "" then
      execute_search(state.search_term, { focus = true })
    end
  end, opts)

  vim.keymap.set("n", next_pane, focus_input, opts)
  vim.keymap.set("n", prev_pane, focus_include, opts)
end

------------------------------------------------------------------------
-- Live search (as-you-type)
------------------------------------------------------------------------
run_live_search = function()
  if state.closing then
    return
  end
  local query = get_buf_line(state.input_buf)
  if query == nil then
    return
  end
  local exclude = get_buf_line(state.exclude_buf) or state.exclude_text
  local include = get_buf_line(state.include_buf) or state.include_text
  local key = query .. "\1" .. exclude .. "\1" .. include
  if key == state.last_search_key then
    return
  end

  local live = live_config()
  local min_chars = live.min_chars or 2
  if #query < min_chars then
    cancel_search()
    state.last_search_key = nil
    state.results = {}
    state.tree_data = nil
    state.truncated = false
    set_results_title(" Results ")
    if query == "" then
      set_results_message("Type to search")
    else
      set_results_message(string.format("Type at least %d characters to search", min_chars))
    end
    return
  end

  execute_search(query, { focus = false })
end

schedule_live_search = function()
  if state.closing then
    return
  end
  local live = live_config()
  if live.enabled == false then
    return
  end
  -- Live mode needs the persistent float layout; in split mode searching
  -- creates/steals windows, so it stays <CR>-triggered there.
  local position = (state.config.window or {}).position or "float"
  if position ~= "float" then
    return
  end

  stop_debounce()
  local timer = uv.new_timer()
  if not timer then
    return
  end
  state.debounce_timer = timer
  timer:start(
    live.debounce_ms or 120,
    0,
    vim.schedule_wrap(function()
      if state.debounce_timer ~= timer then
        return -- superseded by a newer keystroke
      end
      stop_debounce()
      run_live_search()
    end)
  )
end

local function attach_live_events(buf)
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = "SearchTree",
    buffer = buf,
    callback = schedule_live_search,
  })
end

------------------------------------------------------------------------
-- Prompt windows (search input + exclude/include bars)
-- Shared by the float layout and split mode; only the geometry differs.
------------------------------------------------------------------------
local function create_prompt_windows(layout)
  state.input_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[state.input_buf].buftype = "nofile"

  state.input_win = vim.api.nvim_open_win(state.input_buf, false, {
    relative = "editor",
    width = layout.width,
    height = 1,
    row = layout.input_row,
    col = layout.col,
    border = "rounded",
    title = " Search ",
    title_pos = "center",
    style = "minimal",
  })

  local half_left = math.max(1, math.floor((layout.width - 2) / 2))
  local half_right = math.max(1, layout.width - 2 - half_left)

  state.exclude_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[state.exclude_buf].buftype = "nofile"

  state.exclude_win = vim.api.nvim_open_win(state.exclude_buf, false, {
    relative = "editor",
    width = half_left,
    height = 1,
    row = layout.filter_row,
    col = layout.col,
    border = "rounded",
    title = " Exclude (globs) ",
    title_pos = "center",
    style = "minimal",
  })

  state.include_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[state.include_buf].buftype = "nofile"

  state.include_win = vim.api.nvim_open_win(state.include_buf, false, {
    relative = "editor",
    width = half_right,
    height = 1,
    row = layout.filter_row,
    col = layout.col + half_left + 2,
    border = "rounded",
    title = " Include (globs) ",
    title_pos = "center",
    style = "minimal",
  })

  if state.exclude_text and state.exclude_text ~= "" then
    vim.api.nvim_buf_set_lines(state.exclude_buf, 0, -1, false, { state.exclude_text })
  end
  if state.include_text and state.include_text ~= "" then
    vim.api.nvim_buf_set_lines(state.include_buf, 0, -1, false, { state.include_text })
  end

  setup_prompt_keymaps(state.input_buf, focus_exclude, focus_results)
  setup_prompt_keymaps(state.exclude_buf, focus_include, focus_input)
  setup_prompt_keymaps(state.include_buf, focus_results, focus_exclude)

  attach_live_events(state.input_buf)
  attach_live_events(state.exclude_buf)
  attach_live_events(state.include_buf)
end

------------------------------------------------------------------------
-- Float layout creation
------------------------------------------------------------------------
create_float_layout = function(config)
  local window_config = config.window or {}
  local columns = vim.o.columns
  local lines = vim.o.lines

  local outer_width = math.floor(columns * (window_config.width or 0.8))
  local outer_height = math.floor(lines * (window_config.height or 0.8))
  -- Clamp so tiny terminals still get a usable (if cramped) layout
  outer_width = math.max(20, math.min(outer_width, columns - 2))
  outer_height = math.max(12, math.min(outer_height, lines - 2))
  local start_row = math.max(0, math.floor((lines - outer_height) / 2))
  local start_col = math.max(0, math.floor((columns - outer_width) / 2))

  local results_width = math.max(10, math.floor((outer_width - 4) / 2))
  local preview_width = math.max(10, outer_width - 4 - results_width)
  local pane_height = math.max(3, outer_height - 8)
  local input_width = outer_width - 2

  vim.api.nvim_create_augroup("SearchTree", { clear = true })

  local render = require("search-tree.render")
  render.setup_highlights()

  -- Results buffer + window
  state.buf = vim.api.nvim_create_buf(false, true)
  vim.bo[state.buf].buftype = "nofile"
  vim.bo[state.buf].filetype = "search-tree"
  vim.bo[state.buf].modifiable = false

  state.win = vim.api.nvim_open_win(state.buf, true, {
    relative = "editor",
    width = results_width,
    height = pane_height,
    row = start_row,
    col = start_col,
    border = "rounded",
    title = " Results ",
    title_pos = "center",
    style = "minimal",
  })
  vim.wo[state.win].number = false
  vim.wo[state.win].relativenumber = false
  vim.wo[state.win].wrap = false

  -- Preview buffer + window
  state.preview_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[state.preview_buf].buftype = "nofile"
  vim.bo[state.preview_buf].modifiable = false

  state.preview_win = vim.api.nvim_open_win(state.preview_buf, false, {
    relative = "editor",
    width = preview_width,
    height = pane_height,
    row = start_row,
    col = start_col + results_width + 2,
    border = "rounded",
    title = " Preview ",
    title_pos = "center",
    style = "minimal",
    focusable = false,
  })
  vim.wo[state.preview_win].number = true
  vim.wo[state.preview_win].relativenumber = false
  vim.wo[state.preview_win].wrap = false

  create_prompt_windows({
    width = input_width,
    col = start_col,
    input_row = start_row + pane_height + 2,
    filter_row = start_row + pane_height + 5,
  })

  setup_results_keymaps()

  -- Autocmds
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = "SearchTree",
    buffer = state.buf,
    callback = function()
      update_selection()
      update_preview()
    end,
  })

  vim.api.nvim_create_autocmd("WinEnter", {
    group = "SearchTree",
    callback = function()
      if vim.api.nvim_get_current_win() == state.win then
        hide_cursor()
        update_selection()
      end
    end,
  })

  vim.api.nvim_create_autocmd("WinLeave", {
    group = "SearchTree",
    callback = function()
      if vim.api.nvim_get_current_win() == state.win then
        restore_cursor()
      end
    end,
  })

  vim.api.nvim_create_autocmd("WinClosed", {
    group = "SearchTree",
    callback = function(args)
      local closed_win = tonumber(args.match)
      if
        closed_win == state.win
        or closed_win == state.preview_win
        or closed_win == state.input_win
        or closed_win == state.exclude_win
        or closed_win == state.include_win
      then
        vim.schedule(function()
          M.close()
        end)
      end
    end,
  })
end

------------------------------------------------------------------------
-- Execute search
------------------------------------------------------------------------
execute_search = function(query, view)
  view = view or {}
  if not query or query == "" then
    return
  end

  local search = require("search-tree.search")

  -- Kill any in-flight search first; its queued callbacks are invalidated
  -- by the generation bump below.
  cancel_search()
  state.search_gen = state.search_gen + 1
  local gen = state.search_gen

  -- Read and store filter bar text
  local exclude = get_buf_line(state.exclude_buf)
  if exclude ~= nil then
    state.exclude_text = exclude
  end
  local include = get_buf_line(state.include_buf)
  if include ~= nil then
    state.include_text = include
  end
  state.last_search_key = query .. "\1" .. state.exclude_text .. "\1" .. state.include_text

  -- Build ripgrep opts — config patterns are already seeded into the UI bars,
  -- so use only the dialog text to avoid double-applying
  local rg_opts = vim.deepcopy(state.config.ripgrep or {})
  rg_opts.exclude_patterns = parse_patterns(state.exclude_text)
  rg_opts.include_patterns = parse_patterns(state.include_text)

  local window_config = state.config.window or {}
  local position = window_config.position or "float"

  if view.focus then
    vim.cmd("stopinsert")
  end

  -- In split mode, close the floating input, exclude, and include
  if position ~= "float" then
    for _, key in ipairs({ "include", "exclude", "input" }) do
      local win_key = key .. "_win"
      local buf_key = key .. "_buf"
      if state[win_key] and vim.api.nvim_win_is_valid(state[win_key]) then
        pcall(vim.api.nvim_win_close, state[win_key], true)
      end
      if state[buf_key] and vim.api.nvim_buf_is_valid(state[buf_key]) then
        pcall(vim.api.nvim_buf_delete, state[buf_key], { force = true })
      end
      state[win_key] = nil
      state[buf_key] = nil
    end
  end

  -- Reset accumulated state for the new search
  state.expanded_files = {}
  state.expanded_dirs = {}
  state.results = {}
  state.truncated = false

  local buf_ok = state.buf and vim.api.nvim_buf_is_valid(state.buf)
  if view.focus then
    -- Explicit search (<CR>/refresh): clear stale results immediately.
    -- Live keystrokes keep the previous tree until fresh results land,
    -- which avoids a blank-flicker on every character.
    if buf_ok then
      set_results_message("Searching for: " .. query .. "…")
      state.tree_data = nil
    end
    focus_results()
  elseif buf_ok and state.tree_data == nil then
    -- Live search with no tree on screen yet ("Type to search" hint):
    -- say we're working rather than leaving the hint up.
    set_results_message("Searching for: " .. query .. "…")
  end

  -- Spinner + streamed count in the title until on_done/cap/cancel.
  start_spinner()

  local function rebuild_and_render()
    local tree_mod = require("search-tree.tree")
    local tree_structure = tree_mod.build_tree(state.results)
    local sorted_tree = tree_mod.sort_tree(tree_structure)
    M.show_tree(sorted_tree, query, state.config, { focus = false, prefill = false })
  end

  state.live_handle = search.search_live(query, rg_opts, {
    on_batch = function(matches)
      if state.closing or gen ~= state.search_gen then
        return
      end
      vim.list_extend(state.results, matches)
      local max = live_config().max_results or 2000
      if #state.results >= max then
        while #state.results > max do
          table.remove(state.results)
        end
        state.truncated = true
        cancel_search() -- stop rg early; on_done is suppressed past this point
      end
      rebuild_and_render()
    end,
    on_done = function(err, _)
      if state.closing or gen ~= state.search_gen then
        return
      end
      state.live_handle = nil
      stop_spinner()
      if err then
        if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
          set_results_message("Search error: " .. errors.format(err))
        else
          log.error("Search failed: " .. errors.format(err))
        end
        state.tree_data = nil
        set_results_title(" Results ")
        return
      end
      if #state.results == 0 then
        set_results_message("No matches found for: " .. query)
        state.tree_data = nil
        set_results_title(" Results (0) ")
        return
      end
      rebuild_and_render()
    end,
  })
end

------------------------------------------------------------------------
-- Open input UI
------------------------------------------------------------------------
local function reset_session(config)
  state.config = config
  state.expanded_files = {}
  state.expanded_dirs = {}
  state.line_map = {}
  state.results = {}
  state.truncated = false
  state.last_search_key = nil
  state.previous_win = vim.api.nvim_get_current_win()
  seed_filter_text(config)
end

function M.open_input(config)
  M.close()
  reset_session(config)

  local window_config = config.window or {}
  local position = window_config.position or "float"

  if position == "float" then
    create_float_layout(config)
    if live_config().enabled ~= false then
      set_results_message("Type to search")
    end
    focus_input()
  else
    -- Split mode: floating prompt cluster only; results split appears on <CR>
    vim.api.nvim_create_augroup("SearchTree", { clear = true })

    local win_width = math.floor(vim.o.columns * (window_config.width or 0.8))
    local total_height = math.floor(vim.o.lines * (window_config.height or 0.8))
    local row = math.max(0, math.floor((vim.o.lines - total_height) / 2))
    local col = math.max(0, math.floor((vim.o.columns - win_width) / 2))

    create_prompt_windows({
      width = math.max(20, win_width),
      col = col,
      input_row = row,
      filter_row = row + 3,
    })
    focus_input()
  end
end

---Open the UI and immediately run a search (used by `:SearchTree <term>`).
function M.open_search(config, term)
  M.close()
  reset_session(config)

  local position = (config.window or {}).position or "float"
  if position == "float" then
    create_float_layout(config)
    if state.input_buf and vim.api.nvim_buf_is_valid(state.input_buf) then
      vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { term })
    end
  end

  execute_search(term, { focus = true })
end

------------------------------------------------------------------------
-- Show tree (create/update results view)
------------------------------------------------------------------------
---@param view? { focus?: boolean, prefill?: boolean }
function M.show_tree(tree_data, search_term, config, view)
  view = view or {}
  local focus = view.focus ~= false
  local prefill = view.prefill ~= false

  state.tree_data = tree_data
  state.search_term = search_term
  state.config = config

  local window_config = config.window or {}
  local position = window_config.position or "float"

  if position == "float" then
    if not state.win or not vim.api.nvim_win_is_valid(state.win) then
      state.previous_win = vim.api.nvim_get_current_win()
      create_float_layout(config)
    end
  else
    -- Split mode
    if not state.buf or not vim.api.nvim_buf_is_valid(state.buf) then
      state.buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_name(state.buf, "search-tree")
      vim.bo[state.buf].filetype = "search-tree"
      vim.bo[state.buf].buftype = "nofile"
      vim.bo[state.buf].modifiable = false
      M.setup_keybindings()
    end
    if not state.win or not vim.api.nvim_win_is_valid(state.win) then
      state.previous_win = vim.api.nvim_get_current_win()
      M.create_split_window(window_config)
      if not state.win then
        log.error("window was not created")
        return
      end
    end
  end

  -- Render tree
  local render = require("search-tree.render")
  local lines, highlights, line_map = render.render_tree(tree_data, state.expanded_files, state.expanded_dirs, config)
  state.line_map = {}
  for i, info in ipairs(line_map) do
    state.line_map[i] = info
  end

  -- Update results buffer
  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false

  -- Apply highlights (extmarks in a dedicated namespace)
  render.setup_highlights()
  vim.api.nvim_buf_clear_namespace(state.buf, results_ns, 0, -1)
  for _, hl in ipairs(highlights) do
    local hl_group, line_num, start_col, end_col = hl[1], hl[2], hl[3], hl[4]
    start_col = start_col or 0
    if not end_col or end_col == -1 then
      end_col = #(lines[line_num] or "")
    end
    if end_col > start_col then
      pcall(vim.api.nvim_buf_set_extmark, state.buf, results_ns, line_num - 1, start_col, {
        end_col = end_col,
        hl_group = hl_group,
        priority = 100,
      })
    end
  end

  if position == "float" then
    -- Update results title with count (spinner variant while rg still runs)
    set_results_title(results_title(tree_data.count or 0))

    if prefill then
      -- Pre-fill input with search term
      if state.input_buf and vim.api.nvim_buf_is_valid(state.input_buf) then
        vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { search_term })
      end
      if state.exclude_buf and vim.api.nvim_buf_is_valid(state.exclude_buf) and state.exclude_text ~= "" then
        vim.api.nvim_buf_set_lines(state.exclude_buf, 0, -1, false, { state.exclude_text })
      end
      if state.include_buf and vim.api.nvim_buf_is_valid(state.include_buf) and state.include_text ~= "" then
        vim.api.nvim_buf_set_lines(state.include_buf, 0, -1, false, { state.include_text })
      end
    end

    if focus then
      focus_results()
    end

    -- Schedule preview update
    vim.schedule(update_preview)
  else
    -- Split mode: set buffer on window + window options
    vim.api.nvim_win_set_buf(state.win, state.buf)
    vim.wo[state.win].number = false
    vim.wo[state.win].relativenumber = false
    vim.wo[state.win].wrap = false
  end
end

------------------------------------------------------------------------
-- Split window creation
------------------------------------------------------------------------
function M.create_split_window(config)
  local split_cmd = config.split_position == "right" and "vsplit" or "split"
  vim.cmd(split_cmd)
  state.win = vim.api.nvim_get_current_win()

  if config.width and config.split_position == "right" then
    local width = math.floor(vim.o.columns * config.width)
    vim.api.nvim_win_set_width(state.win, width)
  elseif config.height and config.split_position ~= "right" then
    local height = math.floor(vim.o.lines * config.height)
    vim.api.nvim_win_set_height(state.win, height)
  end
end

------------------------------------------------------------------------
-- Tree operations
------------------------------------------------------------------------
local function rerender()
  M.show_tree(state.tree_data, state.search_term, state.config, { focus = false, prefill = false })
end

function M.toggle_expansion()
  local line_num = vim.api.nvim_win_get_cursor(state.win)[1]
  local line_info = state.line_map[line_num]
  if not line_info then
    return
  end

  if line_info.type == "file" then
    state.expanded_files[line_info.path] = not state.expanded_files[line_info.path]
  elseif line_info.type == "directory" then
    local currently_expanded = state.expanded_dirs[line_info.path] ~= false
    state.expanded_dirs[line_info.path] = not currently_expanded
  else
    return
  end

  rerender()
  pcall(vim.api.nvim_win_set_cursor, state.win, { line_num, 0 })
end

function M.toggle_file()
  M.toggle_expansion()
end

-- Move to a window suitable for opening a file (split mode)
local function goto_edit_window()
  if state.previous_win and vim.api.nvim_win_is_valid(state.previous_win) then
    vim.api.nvim_set_current_win(state.previous_win)
    return
  end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if w ~= state.win and vim.api.nvim_win_get_config(w).relative == "" then
      vim.api.nvim_set_current_win(w)
      return
    end
  end
  vim.cmd("vsplit")
end

local function open_file_at(line_info)
  local ok, err = pcall(vim.cmd, "edit " .. vim.fn.fnameescape(line_info.path))
  if not ok then
    log.warn("could not open " .. line_info.path .. ": " .. tostring(err))
    return
  end
  pcall(vim.api.nvim_win_set_cursor, 0, { line_info.line, math.max(0, line_info.column - 1) })
  vim.cmd("normal! zz")
end

function M.jump_to_match()
  local line_num = vim.api.nvim_win_get_cursor(state.win)[1]
  local line_info = state.line_map[line_num]
  if not line_info then
    return
  end

  if line_info.type == "match" then
    local window_config = state.config.window or {}
    local position = window_config.position or "float"

    if position == "split" then
      goto_edit_window()
      open_file_at(line_info)
      if state.win and vim.api.nvim_win_is_valid(state.win) then
        vim.api.nvim_set_current_win(state.win)
      end
    else
      M.close()
      open_file_at(line_info)
    end
  elseif line_info.type == "file" or line_info.type == "directory" then
    M.toggle_expansion()
  end
end

local function expand_all_dirs(node, expanded_dirs)
  if node.path and node.path ~= "." then
    expanded_dirs[node.path] = true
  end
  if node.sorted_dirs then
    for _, dir_entry in ipairs(node.sorted_dirs) do
      expand_all_dirs(dir_entry.node, expanded_dirs)
    end
  end
end

local function collapse_all_dirs(node, expanded_dirs)
  if node.path and node.path ~= "." then
    expanded_dirs[node.path] = false
  end
  if node.sorted_dirs then
    for _, dir_entry in ipairs(node.sorted_dirs) do
      collapse_all_dirs(dir_entry.node, expanded_dirs)
    end
  end
end

function M.toggle_all()
  if not state.tree_data then
    return
  end

  local any_expanded = false
  local has_entries = false
  for _, expanded in pairs(state.expanded_dirs) do
    has_entries = true
    if expanded then
      any_expanded = true
      break
    end
  end

  -- If table is empty, dirs default to expanded (nil ~= false passes in render)
  if not has_entries then
    any_expanded = true
  end

  if any_expanded then
    collapse_all_dirs(state.tree_data, state.expanded_dirs)
  else
    expand_all_dirs(state.tree_data, state.expanded_dirs)
  end

  rerender()
end

function M.expand()
  local line_num = vim.api.nvim_win_get_cursor(state.win)[1]
  local line_info = state.line_map[line_num]
  if not line_info then
    return
  end

  if line_info.type == "file" then
    state.expanded_files[line_info.path] = true
  elseif line_info.type == "directory" then
    state.expanded_dirs[line_info.path] = true
  else
    return
  end

  rerender()
  pcall(vim.api.nvim_win_set_cursor, state.win, { line_num, 0 })
end

function M.collapse()
  local line_num = vim.api.nvim_win_get_cursor(state.win)[1]
  local line_info = state.line_map[line_num]
  if not line_info then
    return
  end

  if line_info.type == "match" then
    -- Leaf node: find parent file and collapse it
    for i = line_num - 1, 1, -1 do
      if state.line_map[i].type == "file" and state.line_map[i].path == line_info.path then
        state.expanded_files[line_info.path] = false
        rerender()
        pcall(vim.api.nvim_win_set_cursor, state.win, { i, 0 })
        return
      end
    end
  elseif line_info.type == "file" then
    if state.expanded_files[line_info.path] then
      -- Expanded: collapse this file
      state.expanded_files[line_info.path] = false
      rerender()
      pcall(vim.api.nvim_win_set_cursor, state.win, { line_num, 0 })
    else
      -- Already collapsed: jump to parent directory and collapse it
      local parent_path = vim.fn.fnamemodify(line_info.path, ":h")
      if parent_path == "." then
        return
      end
      for i = line_num - 1, 1, -1 do
        if state.line_map[i].type == "directory" and state.line_map[i].path == parent_path then
          state.expanded_dirs[parent_path] = false
          rerender()
          pcall(vim.api.nvim_win_set_cursor, state.win, { i, 0 })
          return
        end
      end
    end
  elseif line_info.type == "directory" then
    if state.expanded_dirs[line_info.path] ~= false then
      -- Expanded: collapse this directory
      state.expanded_dirs[line_info.path] = false
      rerender()
      pcall(vim.api.nvim_win_set_cursor, state.win, { line_num, 0 })
    else
      -- Already collapsed: jump to parent directory and collapse it
      local parent_path = vim.fn.fnamemodify(line_info.path, ":h")
      if parent_path == "." then
        return
      end
      for i = line_num - 1, 1, -1 do
        if state.line_map[i].type == "directory" and state.line_map[i].path == parent_path then
          state.expanded_dirs[parent_path] = false
          rerender()
          pcall(vim.api.nvim_win_set_cursor, state.win, { i, 0 })
          return
        end
      end
    end
  end
end

------------------------------------------------------------------------
-- Keybindings for split mode (backward compat)
------------------------------------------------------------------------
M.setup_keybindings = setup_results_keymaps

return M
