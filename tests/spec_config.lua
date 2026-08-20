local config = require("search-tree.config")

it("setup merges user options over fresh defaults", function()
  config.setup({ window = { position = "split" } })
  eq(config.options.window.position, "split")
  eq(config.options.window.width, 0.8, "unrelated defaults should survive")

  -- second setup must not inherit the first call's overrides
  config.setup({})
  eq(config.options.window.position, "float")
end)

it("setup rejects invalid window.width", function()
  local ok_call = pcall(config.setup, { window = { width = 200 } })
  eq(ok_call, false)
  config.setup({})
end)

it("setup rejects invalid window.position", function()
  local ok_call = pcall(config.setup, { window = { position = "bottom" } })
  eq(ok_call, false)
  config.setup({})
end)

it("live defaults are present and valid", function()
  config.setup({})
  eq(config.options.live.enabled, true)
  ok(config.options.live.debounce_ms >= 0)
  ok(config.options.live.min_chars >= 1)
  ok(config.options.live.max_results >= 1)
end)

it("setup rejects invalid live options", function()
  local ok_call = pcall(config.setup, { live = { debounce_ms = -5 } })
  eq(ok_call, false)
  config.setup({})
end)

it("read-only config proxy exposes options and blocks writes", function()
  config.setup({ debug = true })
  local st = require("search-tree")
  eq(st.config.debug, true)
  local ok_write = pcall(function()
    st.config.debug = false
  end)
  eq(ok_write, false)
  config.setup({})
end)
