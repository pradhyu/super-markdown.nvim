-- Headless test suite for Spec LSP Hover/Definition, Env Invariants, Smart Link Paste, and Cheatsheet Help
local passed = 0
local failed = 0

local function assert_true(cond, msg)
  if cond then
    passed = passed + 1
  else
    failed = failed + 1
    print("  [FAIL] " .. tostring(msg))
  end
end

local function assert_eq(a, b, msg)
  if a == b then
    passed = passed + 1
  else
    failed = failed + 1
    print(string.format("  [FAIL] %s (got=%s, expected=%s)", tostring(msg), vim.inspect(a), vim.inspect(b)))
  end
end

print("=== Running super-markdown.nvim Spec LSP, Env, Smart Paste & Help Suite ===")

local sm = require("super-markdown")
local config = require("super-markdown.config")
local spec_lsp = require("super-markdown.spec.lsp")
local link_tool = require("super-markdown.tools.link")
local help = require("super-markdown.help")

sm.setup({ render = { enabled = true } })
vim.cmd("runtime! plugin/super-markdown.lua")

-- [Test 1] Environment Variable Overrides (SPEC.md Section 6.3)
print("\n[Test 1] Environment Invariants (SUPER_MARKDOWN_RENDERER & SUPER_MARKDOWN_CACHE_DIR)")
local saved_env_renderer = vim.env.SUPER_MARKDOWN_RENDERER
local saved_env_cache = vim.env.SUPER_MARKDOWN_CACHE_DIR

vim.env.SUPER_MARKDOWN_RENDERER = "internal"
vim.env.SUPER_MARKDOWN_CACHE_DIR = "/tmp/sm-custom-cache"
config.setup({})
assert_eq(config.options.mermaid.renderer, "internal", "SUPER_MARKDOWN_RENDERER=internal overrides default renderer")
assert_eq(config.options.mermaid.cache_dir, "/tmp/sm-custom-cache/super_markdown/mermaid", "SUPER_MARKDOWN_CACHE_DIR overrides mermaid cache root")

vim.env.SUPER_MARKDOWN_RENDERER = "invalid_engine"
config.setup({})
assert_eq(config.options.mermaid.renderer, "auto", "Invalid SUPER_MARKDOWN_RENDERER safely falls back to default")

vim.env.SUPER_MARKDOWN_RENDERER = saved_env_renderer
vim.env.SUPER_MARKDOWN_CACHE_DIR = saved_env_cache
config.setup({})

-- [Test 2] Smart Link Paste (SPEC.md Section 1.2 & tools.auto_link_paste)
print("\n[Test 2] Smart Link Paste (URL over visual selection)")
assert_eq(link_tool.extract_url("https://neovim.io/doc"), "https://neovim.io/doc", "extract_url accepts https URL")
assert_eq(link_tool.extract_url("  http://localhost:8080/api  "), "http://localhost:8080/api", "extract_url trims whitespace around URL")
assert_eq(link_tool.extract_url("not a url"), nil, "extract_url rejects plain text")
assert_eq(link_tool.extract_url("https://a.com\nhttps://b.com"), nil, "extract_url rejects multiline text")
assert_eq(link_tool.format_link_paste("Neovim Docs", "https://neovim.io"), "[Neovim Docs](https://neovim.io)", "format_link_paste wraps selection into markdown link")
assert_eq(link_tool.format_link_paste("[Already](https://a.com)", "https://b.com"), nil, "format_link_paste skips already-formatted markdown links")

-- End-to-end visual selection smart paste in buffer
local paste_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_lines(paste_buf, 0, -1, false, { "Check out Neovim Docs today." })
vim.api.nvim_set_current_buf(paste_buf)
vim.fn.setreg("+", "https://neovim.io")
vim.api.nvim_win_set_cursor(0, { 1, 10 }) -- 'N' in "Neovim Docs"
vim.cmd("normal! v10l") -- select "Neovim Docs"
local did_wrap = link_tool.smart_paste("+")
assert_eq(did_wrap, true, "smart_paste wrapped visual selection with URL from + register")
local pasted_line = vim.api.nvim_buf_get_lines(paste_buf, 0, 1, false)[1]
assert_eq(pasted_line, "Check out [Neovim Docs](https://neovim.io) today.", "Buffer text updated with markdown link cleanly")
pcall(vim.api.nvim_buf_delete, paste_buf, { force = true })

-- [Test 3] Live LSP Hover & Definition for Spec Cross-References
print("\n[Test 3] Live In-Process LSP Hover & Go-to-Definition for Spec Cross-References")
local tmp_spec = vim.fn.tempname() .. ".md"
local spec_lines = {
  "# Auth Architecture Spec",
  "",
  "## Architecture Overview",
  "- [x] Design token store",
  "- [ ] Add rotation tests",
  "Core authentication service details.",
  "",
  "## Requirements",
  "**REQ-01**: Token Rotation Engine",
  "Refresh tokens must be single-use and expire in 15m.",
  "- @impl: lua/super-markdown/config.lua:1",
  "- @test: tests/test_spec_review_suite.lua:1",
  "",
  "## Cross-References",
  "See REQ-01 for details and [Architecture](#architecture-overview) for context.",
  "Two tags on one line: @impl: lua/super-markdown/init.lua:1 and @test: tests/run_all.lua:1",
  "Missing file ref: @impl: lua/super-markdown/does_not_exist.lua:1",
  "Uses `SUPER_MARKDOWN_RENDERER` at runtime.",
  "",
  "## Environment Variables",
  "| Variable | Description | Default |",
  "| :--- | :--- | :--- |",
  "| `SUPER_MARKDOWN_RENDERER` | Override diagram renderer | `auto` |",
}
vim.fn.writefile(spec_lines, tmp_spec)
vim.cmd("edit " .. vim.fn.fnameescape(tmp_spec))
local sbuf = vim.api.nvim_get_current_buf()
vim.bo[sbuf].filetype = "markdown"

-- Wait/attach LSP client
local cid = spec_lsp.attach(sbuf)
assert_true(cid ~= nil, "In-process super-markdown LSP attached cleanly")
local clients = vim.lsp.get_clients({ bufnr = sbuf, name = "super-markdown" })
assert_eq(#clients, 1, "Exactly one super-markdown LSP client attached (no duplicates)")
local cid2 = spec_lsp.attach(sbuf)
assert_eq(cid2, cid, "Re-attaching returns existing client ID without duplicate spawn")

-- 3a. Requirement cross-reference hover & definition (line 15: "See REQ-01 ...")
local req_col = spec_lines[15]:find("REQ%-01")
local req_res = spec_lsp.resolve_at(sbuf, 15, req_col)
assert_true(req_res ~= nil and req_res.kind == "requirement", "Resolved REQ-01 cross-reference")
assert_true(req_res.markdown:find("Token Rotation Engine", 1, true) ~= nil, "Hover includes REQ-01 title")
assert_true(req_res.markdown:find("lua/super-markdown/config.lua:1", 1, true) ~= nil, "Hover includes @impl traceability")
assert_true(req_res.definition ~= nil and req_res.definition.range.start.line == 8, "Definition points to REQ-01 line (0-indexed 8 = L9)")

-- 3b. Anchor cross-reference hover (line 15: "[Architecture](#architecture-overview)")
local anc_col = spec_lines[15]:find("#architecture%-overview")
local anc_res = spec_lsp.resolve_at(sbuf, 15, anc_col)
assert_true(anc_res ~= nil and anc_res.kind == "anchor", "Resolved #architecture-overview anchor")
assert_true(anc_res.markdown:find("Architecture Overview", 1, true) ~= nil, "Anchor hover shows target heading")
assert_true(anc_res.markdown:find("Tasks: 1/2", 1, true) ~= nil, "Anchor hover shows section task rollup")
assert_true(anc_res.definition ~= nil and anc_res.definition.range.start.line == 2, "Anchor definition points to heading line")

-- 3c. Multiple @impl/@test tags on one line resolve independently by column
local impl_col = spec_lines[16]:find("@impl:")
local test_col = spec_lines[16]:find("@test:")
local impl_res = spec_lsp.resolve_at(sbuf, 16, impl_col + 2)
local test_res = spec_lsp.resolve_at(sbuf, 16, test_col + 2)
assert_true(impl_res ~= nil and impl_res.markdown:find("init.lua", 1, true) ~= nil, "First tag on line resolves to init.lua snippet")
assert_true(impl_res.markdown:find("```lua", 1, true) ~= nil, "File hover includes syntax-highlighted lua code fence")
assert_true(test_res ~= nil and test_res.markdown:find("run_all.lua", 1, true) ~= nil, "Second tag on line resolves to run_all.lua snippet")

-- 3d. Missing file reference shows missing status cleanly
local miss_col = spec_lines[17]:find("@impl:")
local miss_res = spec_lsp.resolve_at(sbuf, 17, miss_col + 2)
assert_true(miss_res ~= nil and miss_res.markdown:find("Missing file", 1, true) ~= nil, "Missing file ref reports missing status cleanly")

-- 3e. Declared env var cross-reference hover (line 18: "Uses `SUPER_MARKDOWN_RENDERER`")
local env_col = spec_lines[18]:find("SUPER_MARKDOWN_RENDERER")
local env_res = spec_lsp.resolve_at(sbuf, 18, env_col)
assert_true(env_res ~= nil and env_res.kind == "env_var", "Resolved SUPER_MARKDOWN_RENDERER env var")
assert_true(env_res.markdown:find("Override diagram renderer", 1, true) ~= nil, "Env var hover includes table description")
assert_true(env_res.markdown:find("`auto`", 1, true) ~= nil, "Env var hover includes default value")

-- 3f. Real Neovim LSP protocol round-trip: textDocument/hover & textDocument/definition
local lsp_params = {
  textDocument = { uri = vim.uri_from_bufnr(sbuf) },
  position = { line = 14, character = req_col - 1 },
}
local hover_resp = vim.lsp.buf_request_sync(sbuf, "textDocument/hover", lsp_params, 1000)
local got_lsp_hover = false
for _, r in pairs(hover_resp or {}) do
  if r.result and r.result.contents and r.result.contents.value and r.result.contents.value:find("Token Rotation Engine", 1, true) then
    got_lsp_hover = true
  end
end
assert_true(got_lsp_hover, "Real LSP textDocument/hover protocol returned REQ-01 hover card")

local def_resp = vim.lsp.buf_request_sync(sbuf, "textDocument/definition", lsp_params, 1000)
local got_lsp_def = false
for _, r in pairs(def_resp or {}) do
  if r.result and r.result.range and r.result.range.start.line == 8 then
    got_lsp_def = true
  end
end
assert_true(got_lsp_def, "Real LSP textDocument/definition protocol returned REQ-01 definition location")

-- 3g. Direct :SuperMarkdown hover command opens floating window
vim.api.nvim_win_set_cursor(0, { 15, req_col - 1 })
local hover_ui = spec_lsp.hover(sbuf)
assert_true(hover_ui ~= nil and hover_ui.win ~= nil and vim.api.nvim_win_is_valid(hover_ui.win), "spec_lsp.hover() opened floating preview window")
pcall(vim.api.nvim_win_close, hover_ui.win, true)

-- [Test 4] Colorful Shortcut Cheatsheet (`help.lua` & `<leader>m?`)
print("\n[Test 4] Colorful Shortcut Cheatsheet Popup")
help.open("editor")
assert_eq(help.is_open(), true, "help.open('editor') opened cheatsheet float")
local hbuf = vim.api.nvim_get_current_buf()
local hlines = vim.api.nvim_buf_get_lines(hbuf, 0, -1, false)
local htext = table.concat(hlines, "\n")
assert_true(htext:find("Diff Triage & AI Harness Review Loop", 1, true) ~= nil, "Cheatsheet includes Diff Triage section")
assert_true(htext:find("Spec Review, Eyeballer & Traceability", 1, true) ~= nil, "Cheatsheet includes Spec Review section")
assert_true(htext:find("Live Spec LSP Hover", 1, true) ~= nil, "Cheatsheet documents Live Spec LSP Hover")
local hmarks = vim.api.nvim_buf_get_extmarks(hbuf, vim.api.nvim_create_namespace("super_markdown_help"), 0, -1, {})
assert_true(#hmarks > 40, "Cheatsheet populated rich color extmarks (" .. #hmarks .. ")")
help.close()
assert_eq(help.is_open(), false, "help.close() closed cheatsheet cleanly")

-- Verify <leader>m? keymap registered on markdown buffer
local found_help_km = false
for _, km_entry in ipairs(vim.api.nvim_buf_get_keymap(sbuf, "n")) do
  if km_entry.desc and km_entry.desc:find("Cheatsheet", 1, true) then
    found_help_km = true
    break
  end
end
assert_true(found_help_km, "Buffer-local <leader>m? cheatsheet keymap registered on markdown buffer")

-- Cleanup
spec_lsp.detach(sbuf)
pcall(vim.api.nvim_buf_delete, sbuf, { force = true })
pcall(os.remove, tmp_spec)

print(string.format("\n=== Spec LSP, Env, Smart Paste & Help Suite: %d Passed, %d Failed ===", passed, failed))
if failed > 0 then
  vim.cmd("cquit 1")
end
