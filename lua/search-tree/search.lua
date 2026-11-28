---@class search-tree.search
local M = {}

local errors = require("search-tree.errors")
local log = require("search-tree.log")

---A single ripgrep match in vimgrep-style format.
---@class search-tree.Match
---@field file string    Path relative to the search cwd.
---@field line integer   1-based line number.
---@field column integer 1-based column.
---@field text string    Match line text (trimmed, may be truncated for display).

---Async search callback.
---@alias search-tree.SearchCallback fun(results: search-tree.Match[], err: search-tree.Error|nil)

---Parse a single vimgrep line (`file:line:col:text`).
---@param line string
---@return search-tree.Match|nil
function M.parse_line(line)
  -- Non-greedy file match so text containing `:12:34:` isn't split there,
  -- while still allowing colons in the path itself (Windows drives).
  local file, line_num, col, text = line:match("^(.-):(%d+):(%d+):(.+)$")
  if not file or file == "" then
    return nil
  end

  file = file:gsub("^%.%/", "")

  return {
    file = file,
    line = tonumber(line_num),
    column = tonumber(col),
    text = text:gsub("^%s+", ""):gsub("%s+$", ""),
  }
end

---Convert a user glob pattern to ripgrep's expected glob syntax.
---@param pattern string
---@return string
local function convert_glob_pattern(pattern)
  pattern = pattern:gsub("/%*$", "/**")
  return pattern
end

---Build the argv to invoke for a given search.
---@param term string
---@param opts search-tree.RipgrepConfig
---@param stream? boolean  Line-buffer rg's stdout so matches arrive as found.
---@return string[]
local function build_cmd(term, opts, stream)
  local cmd = { "rg", "--vimgrep", "--no-heading" }

  if stream then
    -- rg block-buffers stdout when it's a pipe (always, here), so on a big
    -- repo with sparse hits nothing shows until ~8KB accumulates or rg
    -- exits. Line buffering costs some throughput on dense searches, but
    -- the live path caps and kills rg early anyway.
    table.insert(cmd, "--line-buffered")
  end

  if not opts.case_sensitive then
    table.insert(cmd, "--ignore-case")
  end

  if opts.file_types then
    table.insert(cmd, "--type")
    table.insert(cmd, opts.file_types)
  end

  if opts.exclude_patterns and #opts.exclude_patterns > 0 then
    for _, pattern in ipairs(opts.exclude_patterns) do
      table.insert(cmd, "--glob")
      table.insert(cmd, "!" .. convert_glob_pattern(pattern))
    end
  end

  if opts.include_patterns and #opts.include_patterns > 0 then
    for _, pattern in ipairs(opts.include_patterns) do
      table.insert(cmd, "--glob")
      table.insert(cmd, convert_glob_pattern(pattern))
    end
  end

  -- `-e` so terms starting with `-` aren't parsed as rg flags
  table.insert(cmd, "-e")
  table.insert(cmd, term)
  -- Explicit search path. Without it, rg reads from stdin whenever stdin is a
  -- pipe (which jobstart always provides) and blocks forever — this was the
  -- source of stray rg processes in earlier live-search attempts.
  table.insert(cmd, ".")
  return cmd
end

-- Exposed for tests only.
M._build_cmd = build_cmd

---Parse the full stdout of ripgrep into match objects.
---@param stdout string
---@return search-tree.Match[]
local function parse_output(stdout)
  local results = {}
  for line in vim.gsplit(stdout or "", "\n", { plain = true }) do
    if line ~= "" then
      local match = M.parse_line(line)
      if match then
        table.insert(results, match)
      end
    end
  end
  return results
end

---Detect "no files were searched" errors, which we treat as zero results.
---@param stderr string
---@return boolean
local function is_empty_globs(stderr)
  return stderr ~= nil and stderr:find("No files were searched") ~= nil
end

---Run ripgrep asynchronously and invoke `callback` on the main loop.
---
---On `vim.system` builds (Neovim 0.10+) we use that; older Neovims fall back
---to `vim.fn.jobstart`. Either path normalizes ripgrep exit codes:
---  * 0 — matches → callback(results, nil)
---  * 1 — no matches → callback({}, nil)
---  * 2 + "No files were searched" → callback({}, nil)
---  * anything else → callback({}, typed error)
---@param term string
---@param opts search-tree.RipgrepConfig & { cwd?: string }
---@param callback search-tree.SearchCallback
---@return integer|nil job_id Returned only for the jobstart fallback path.
function M.search_async(term, opts, callback)
  if type(term) ~= "string" or term == "" then
    callback({}, errors.new("invalid_args", "search term must be a non-empty string"))
    return
  end
  if type(callback) ~= "function" then
    error("search_async: callback must be a function")
  end

  if vim.fn.executable("rg") ~= 1 then
    callback(
      {},
      errors.new(
        "ripgrep_missing",
        "ripgrep (rg) is not installed or not in PATH",
        "install from https://github.com/BurntSushi/ripgrep"
      )
    )
    return
  end

  opts = opts or {}
  local cwd = opts.cwd or vim.fn.getcwd()
  local cmd_parts = build_cmd(term, opts)

  log.debug("rg " .. table.concat(cmd_parts, " ", 2))

  if vim.system then
    vim.system(cmd_parts, { cwd = cwd, text = true }, function(obj)
      vim.schedule(function()
        if obj.code == 1 then
          callback({}, nil)
          return
        end
        if obj.code == 2 and is_empty_globs(obj.stderr or "") then
          callback({}, nil)
          return
        end
        if obj.code ~= 0 then
          -- rg exits 2 when *some* files errored (unreadable, etc.) even if
          -- matches were found; keep the partial results in that case.
          local partial = obj.code == 2 and parse_output(obj.stdout) or {}
          if #partial > 0 then
            callback(partial, nil)
            return
          end
          callback(
            {},
            errors.new(
              "ripgrep_failed",
              "ripgrep exited with code " .. tostring(obj.code),
              (obj.stderr or ""):gsub("\n+$", "")
            )
          )
          return
        end
        callback(parse_output(obj.stdout), nil)
      end)
    end)
    return
  end

  -- Fallback: vim.fn.jobstart for Neovim < 0.10
  local stdout_lines = {}
  local stderr_lines = {}
  local job_completed = false

  local job_id = vim.fn.jobstart(cmd_parts, {
    cwd = cwd,
    stdout_buffered = true,
    stderr_buffered = true,
    on_stdout = function(_, data)
      for _, line in ipairs(data) do
        if line ~= "" then
          table.insert(stdout_lines, line)
        end
      end
    end,
    on_stderr = function(_, data)
      for _, line in ipairs(data) do
        if line ~= "" then
          table.insert(stderr_lines, line)
        end
      end
    end,
    on_exit = function(_, exit_code)
      if job_completed then
        return
      end
      job_completed = true

      vim.schedule(function()
        local stderr = table.concat(stderr_lines, "\n")
        if exit_code == 1 then
          callback({}, nil)
        elseif exit_code == 2 and is_empty_globs(stderr) then
          callback({}, nil)
        elseif exit_code == 2 and #stdout_lines > 0 then
          callback(parse_output(table.concat(stdout_lines, "\n")), nil)
        elseif exit_code ~= 0 then
          callback({}, errors.new("ripgrep_failed", "ripgrep exited with code " .. tostring(exit_code), stderr))
        else
          callback(parse_output(table.concat(stdout_lines, "\n")), nil)
        end
      end)
    end,
  })

  if job_id <= 0 then
    callback(
      {},
      errors.new("job_start_failed", "failed to start ripgrep job", "jobstart returned " .. tostring(job_id))
    )
    return
  end

  pcall(vim.fn.chanclose, job_id, "stdin")
  return job_id
end

---Handle for an in-flight live search.
---@class search-tree.LiveHandle
---@field cancel fun()               Kill the rg process; no callbacks fire after this.
---@field is_active fun(): boolean

---Callbacks for `search_live`. Both run on the main loop.
---@class search-tree.LiveHandlers
---@field on_batch fun(matches: search-tree.Match[])                    New matches since the last flush.
---@field on_done fun(err: search-tree.Error|nil, total: integer)       Search finished (never fires after cancel).

-- Minimum interval between on_batch flushes. Matches are accumulated and
-- delivered in one scheduled callback per window — never one per match.
local FLUSH_MS = 80

---Run ripgrep and stream matches incrementally.
---
---Process-lifecycle guarantees (this is what makes live search safe):
---  * Exactly one rg process per handle; `cancel()` kills it via `jobstop`.
---  * After `cancel()` no callback ever fires, even if output or exit events
---    are already queued.
---  * `on_done` fires exactly once (unless cancelled), after the final flush.
---@param term string
---@param opts search-tree.RipgrepConfig & { cwd?: string }
---@param handlers search-tree.LiveHandlers
---@return search-tree.LiveHandle|nil handle nil if the search could not start (on_done gets the error).
function M.search_live(term, opts, handlers)
  local function fail(err)
    vim.schedule(function()
      handlers.on_done(err, 0)
    end)
    return nil
  end

  if type(term) ~= "string" or term == "" then
    return fail(errors.new("invalid_args", "search term must be a non-empty string"))
  end
  if vim.fn.executable("rg") ~= 1 then
    return fail(
      errors.new(
        "ripgrep_missing",
        "ripgrep (rg) is not installed or not in PATH",
        "install from https://github.com/BurntSushi/ripgrep"
      )
    )
  end

  opts = opts or {}
  local cwd = opts.cwd or vim.fn.getcwd()
  local cmd_parts = build_cmd(term, opts, true)

  log.debug("rg (live) " .. table.concat(cmd_parts, " ", 2))

  local cancelled = false
  local done = false
  local batch = {}
  local total = 0
  local flush_scheduled = false
  local stderr_lines = {}
  local pending = "" -- partial last line carried between stdout chunks

  local function flush()
    flush_scheduled = false
    if cancelled or #batch == 0 then
      return
    end
    local out = batch
    batch = {}
    handlers.on_batch(out)
  end

  local job_id
  job_id = vim.fn.jobstart(cmd_parts, {
    cwd = cwd,
    stdout_buffered = false,
    on_stdout = function(_, data)
      if cancelled then
        return
      end
      -- Unbuffered jobstart chunks split lines arbitrarily: the first entry
      -- continues the previous partial line, the last entry may be partial.
      data[1] = pending .. data[1]
      pending = table.remove(data) or ""
      for _, line in ipairs(data) do
        if line ~= "" then
          local match = M.parse_line(line)
          if match then
            total = total + 1
            table.insert(batch, match)
          end
        end
      end
      if not flush_scheduled and #batch > 0 then
        flush_scheduled = true
        vim.defer_fn(flush, FLUSH_MS)
      end
    end,
    on_stderr = function(_, data)
      for _, line in ipairs(data) do
        if line ~= "" then
          table.insert(stderr_lines, line)
        end
      end
    end,
    on_exit = function(_, exit_code)
      vim.schedule(function()
        if cancelled or done then
          return
        end
        done = true
        if pending ~= "" then
          local match = M.parse_line(pending)
          if match then
            total = total + 1
            table.insert(batch, match)
          end
          pending = ""
        end
        if #batch > 0 then
          local out = batch
          batch = {}
          handlers.on_batch(out)
        end
        local stderr = table.concat(stderr_lines, "\n")
        if exit_code == 0 or exit_code == 1 then
          handlers.on_done(nil, total)
        elseif exit_code == 2 and (is_empty_globs(stderr) or total > 0) then
          -- empty glob set, or partial per-file errors with usable matches
          handlers.on_done(nil, total)
        else
          handlers.on_done(
            errors.new("ripgrep_failed", "ripgrep exited with code " .. tostring(exit_code), stderr),
            total
          )
        end
      end)
    end,
  })

  if job_id <= 0 then
    return fail(errors.new("job_start_failed", "failed to start ripgrep job", "jobstart returned " .. tostring(job_id)))
  end

  pcall(vim.fn.chanclose, job_id, "stdin")

  return {
    cancel = function()
      if cancelled or done then
        return
      end
      cancelled = true
      pcall(vim.fn.jobstop, job_id)
    end,
    is_active = function()
      return not cancelled and not done
    end,
  }
end

return M
