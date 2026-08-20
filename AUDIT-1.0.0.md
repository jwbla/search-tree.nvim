# search-tree.nvim — 1.0.0 Audit & Changes

Working notes from the pre-1.0 audit (2026-07-02). This file is untracked scratch —
delete it whenever you're done with it. Everything below is implemented, tested
(31 headless tests, all passing), and stylua-clean.

---

## The headline: live search is back, and the old bug is understood

You remembered "stray ripgrep threads" from the reverted live-search attempt
(`f78531b`, reverted in `6d6edc6`). I found the root cause, and it's satisfying:

**ripgrep reads from stdin when stdin is a pipe and no search path is given.**
`vim.fn.jobstart` *always* gives the child a stdin pipe, so every rg spawned
that way ignored the filesystem, sat blocked on stdin forever, and never exited.
Each search added one more zombie rg. (`vim.system` doesn't allocate a stdin
pipe, which is why the non-streaming path worked.)

The old attempt had three more compounding problems:
1. **No cancellation** — new searches never killed the previous job.
2. **One `vim.schedule` per match** — broad searches queued tens of thousands
   of main-loop callbacks and froze the UI.
3. **No generation tracking** — late callbacks from a dead search wrote into
   the new search's tree.

### The new implementation (`search.search_live` + ui pipeline)

- Every rg command now gets an explicit `.` search path **and** stdin is closed
  after spawn (belt and suspenders).
- One owned handle per search: it's **killed via `jobstop` before any new
  search starts, and when the UI closes**. After `cancel()` no callback ever
  fires — enforced inside the handle *and* by a generation counter in the UI.
- Matches accumulate in a buffer and flush **at most once per ~80ms** in a
  single scheduled callback. Never per-match scheduling.
- `live.max_results` (default 2000) stops the process early on pathological
  queries (typing `e` in a monorepo) and the title shows `Results (2000+, capped)`.
- Debounce (`live.debounce_ms`, 120ms) + `live.min_chars` (2) gate keystrokes.
- Live mode is float-only; split mode keeps `<CR>`-to-search (creating the
  split mid-keystroke would steal focus). `live.enabled = false` turns it off.

Tests prove the guarantees: `tests/spec_live.lua` includes a **pgrep check that
no rg process survives cancel**, callback-suppression-after-cancel, and a
"cancel A, start B, A must not leak into B" regression test.

---

## Bugs found & fixed

| # | Bug | Fix |
|---|-----|-----|
| 1 | **Crash on any search error in the UI**: `"Search error: " .. err` concatenated a typed error *table* → `attempt to concatenate a table value` | `errors.format(err)` (ui.lua) |
| 2 | Search terms starting with `-` (`-foo`, `--help`) parsed as rg flags | term passed via `-e` |
| 3 | **Stray rg processes** (see above) | explicit `.` path + stdin closed |
| 4 | Overlapping searches raced; a slow old search could overwrite a newer one | generation counter + cancel-before-start |
| 5 | `:SearchTree term` never seeded exclude/include bars from config, so `r` (refresh) silently dropped your configured excludes | direct path now routes through the UI and seeds bars (`ui.open_search`) |
| 6 | "No matches" silently swallowed in split mode before the results window existed | falls back to `vim.notify` |
| 7 | rg exit code 2 with *partial* errors (some unreadable files) discarded all the good matches | partial results kept |
| 8 | `parse_line` broke on Windows drive paths and on text containing `:12:34:` sequences | non-greedy pattern, empty-file guard |
| 9 | Truncation sliced UTF-8 mid-character → mojibake in the tree | boundary-aware truncation |
| 10 | Re-running `setup()` with a different `keymap` leaked the old global mapping | old mapping deleted on re-setup |
| 11 | README claimed default keymap `<leader>pt` (actual: `false`) and still documented the removed `--glob-negate` flag | README rewritten |
| 12 | Huge/binary files froze or garbled the preview pane | >2MB and binary files show a placeholder |
| 13 | Tiny terminals produced invalid float dimensions | clamped layout math |
| 14 | Closing the UI dropped focus on an arbitrary window | focus restored to the window you came from |
| 15 | In split mode, jumping when your original window was gone opened the file inside the tree panel | picks/creates a proper window |
| 16 | `edit` on a modified buffer (E37) threw an unhandled error on jump | pcall + warn |

## Speed

- **Batched streaming** (the big one — described above).
- devicons handle cached; was `pcall(require, ...)` per file line per render.
- Preview failure results are cached (was re-attempting the read on every cursor move).
- Preview re-reads a file only when the path changes (existing behavior, kept).

## Durability / modernization

- All buffer highlights moved from `nvim_buf_add_highlight` (deprecated since
  0.11, will be removed) to extmarks in dedicated namespaces — same API from
  0.7 through nightly.
- **Test suite**: `tests/` — 31 tests, zero dependencies (no plenary), runs via
  `nvim --headless -l tests/run.lua`. Covers parser, command builder, tree
  building/sorting, rendering (incl. UTF-8 truncation), config validation,
  async + streaming search against real rg fixtures, cancellation/no-strays,
  and end-to-end UI (open → stream → expand → jump → focus restore).
- **CI**: new `test` job running the suite on Neovim stable *and* nightly
  (ripgrep installed via apt), alongside the existing stylua + luals jobs.
- `plugin/search-tree.lua` bootstrap: `:SearchTree` now works without calling
  `setup()` (guarded by `vim.g.loaded_search_tree`; setup() remains idempotent).
- `doc/search-tree.txt`: full vimdoc (`:h search-tree`), covering mappings,
  live search, config, highlights, API, health.
- `~200` lines of triplicated prompt-keymap/window code deduplicated into
  `setup_prompt_keymaps` + `create_prompt_windows`, shared by float and split
  modes — one place to fix instead of three.
- `require("search-tree").version = "1.0.0"`; CHANGELOG converted from
  `[Unreleased]` to a dated `[1.0.0]` release.

## New config surface

```lua
live = {
  enabled = true,     -- search as you type (float mode)
  debounce_ms = 120,
  min_chars = 2,
  max_results = 2000,
},
```

Validated in `config.setup()`; reported by `:checkhealth search-tree`.

---

## How to test

### Automated

```sh
make test          # 31 headless tests (needs nvim 0.9+ and rg)
make format-check  # stylua (CI parity) — currently clean
```

### Manual smoke checklist (~5 minutes)

Load the plugin from the local path, e.g.:

```lua
{ dir = "~/dev/search-tree", opts = {} }
```

1. **Live search**: `:SearchTree`, type `function` slowly — results should
   stream/refine per keystroke with no flicker; title shows the live count.
   Type a single char → "Type at least 2 characters" hint. Clear the input →
   "Type to search".
2. **No strays** (the old bug): type a few different queries rapidly, then
   `:!pgrep -a rg` — nothing should be running. Close the UI mid-search
   (Esc while typing in a big repo) and check again.
3. **Cap**: search for `e` in a big repo → title should read
   `Results (2000+, capped)` and the UI should stay perfectly responsive.
4. **Filters**: put `*.lua` in Include → results narrow live. Add an exclude →
   same. Press `r` in results → filters are kept.
5. **Navigation**: Space/l/h expand-collapse, `a` toggle-all, `h` on a match
   bubbles up to collapse the file, `<CR>` on a match jumps there (cursor on
   exact line/col), and focus returns to your original window after `q`.
6. **Preview**: cursor over a match → preview centers the highlighted line.
   Cursor over a binary (e.g. a .png) → "Binary file (no preview)".
7. **Flag-like term**: `:SearchTree --help` → works instead of an rg error.
8. **Error surfacing**: search `(` (invalid regex) → readable
   "Search error: ripgrep exited with code 2 (regex parse error…)" in the
   results pane instead of a Lua crash.
9. **Split mode**: `window.position = "split"` → prompt cluster opens, `<CR>`
   searches (no live mode by design), tree opens in a side split, jumps open in
   your previous window.
10. **No-setup usage**: comment out your `setup()` call → `:SearchTree foo`
    still works via `plugin/search-tree.lua`.
11. `:checkhealth search-tree` → shows rg version + live-search line.
12. `:h search-tree` → after `:helptags ALL` (or your plugin manager does it).

### Release steps when you're happy

```sh
git add -A && git commit          # your call on message
git tag v1.0.0 && git push --tags
```

(CI will run stylua + luals + the test matrix on push.)

---

## Deliberately not done (future ideas)

- **Re-layout on `VimResized`** — floats keep their size if you resize the
  terminal mid-session (pre-existing; close/reopen recovers).
- `case_sensitive = "smart"` (rg `--smart-case`) — nice small follow-up.
- Search history (up-arrow in the input bar).
- Export results to quickfix (`:cexpr`-style) — pairs well with the tree.
- Icons resolve once; devicons lazy-loaded *after* the first render won't
  appear until restart (cached handle). Edge case, noted in code.
