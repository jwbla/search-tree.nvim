.PHONY: help format format-check lint check test clean

help:
	@echo "Available targets:"
	@echo "  format        Format all Lua files with stylua"
	@echo "  format-check  Check formatting without modifying files"
	@echo "  lint          Run lua-language-server diagnostics"
	@echo "  check         Run format-check and lint"
	@echo "  test          Run headless test suite (requires nvim 0.9+ and rg)"
	@echo "  clean         Remove generated artifacts"

format:
	stylua lua/

format-check:
	stylua --check lua/

lint:
	@command -v lua-language-server >/dev/null 2>&1 || { \
		echo "lua-language-server not installed; skipping"; exit 0; }
	lua-language-server --check lua/ --configpath .luarc.json --logpath /tmp/luals-search-tree

check: format-check lint

test:
	nvim --headless -l tests/run.lua

clean:
	rm -rf doc/tags /tmp/luals-search-tree
