-- Test suite for SuperMarkdown Live Web Preview (Mermaid.js) & VS Code integration
local sm = require("super-markdown")
sm.setup({})

local web = require("super-markdown.web_preview")

local passed = 0
local failed = 0

local function assert_eq(actual, expected, msg)
  if actual == expected then
    passed = passed + 1
  else
    failed = failed + 1
    print(string.format("FAIL: %s (expected %s, got %s)", msg, vim.inspect(expected), vim.inspect(actual)))
  end
end

local function assert_true(cond, msg)
  if cond then
    passed = passed + 1
  else
    failed = failed + 1
    print("FAIL: " .. msg)
  end
end

print("\n=== Running super-markdown.nvim Web Preview & VS Code Suite ===\n")

-- [Test 1] HTML template contains Mermaid.js & Diff drawer
print("[Test 1] HTML template check")
local html = web._build_html()
assert_true(html:find("mermaid.min.js", 1, true) ~= nil, "HTML includes Mermaid.js")
assert_true(html:find("marked.min.js", 1, true) ~= nil, "HTML includes Marked.js")
assert_true(html:find("/api/state", 1, true) ~= nil, "HTML polls /api/state for live reload")
assert_true(html:find("diff-panel", 1, true) ~= nil, "HTML includes Git Diff panel")

-- [Test 2] Start libuv HTTP server & verify / and /api/state responses via libuv TCP client
print("\n[Test 2] Live HTTP server responses")
local bufnr = vim.api.nvim_create_buf(true, false)
vim.bo[bufnr].filetype = "markdown"
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
  "# Live Architecture Spec",
  "",
  "```mermaid",
  "flowchart LR",
  "  A[Client] --> B[API]",
  "```",
})

local port, url = web.start(bufnr, { open_browser = false })
assert_true(port ~= nil and port > 0, "Server bound to port: " .. tostring(port))
assert_true(url ~= nil and url:find("http://127.0.0.1:", 1, true) == 1, "Returned valid localhost URL")
assert_eq(web.is_running(), true, "web.is_running() is true")

local function http_get(p, path)
  local done = false
  local response = ""
  local client = vim.uv.new_tcp()
  client:connect("127.0.0.1", p, function(err)
    if err then
      done = true
      pcall(function() client:close() end)
      return
    end
    client:read_start(function(rerr, chunk)
      if rerr or not chunk then
        done = true
        pcall(function() client:close() end)
        return
      end
      response = response .. chunk
    end)
    client:write("GET " .. path .. " HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")
  end)
  vim.wait(3000, function() return done end, 20)
  return response
end

local root_resp = http_get(port, "/")
assert_true(root_resp:find("HTTP/1.1 200 OK", 1, true) ~= nil, "GET / returned 200 OK")
assert_true(root_resp:find("mermaid.min.js", 1, true) ~= nil, "GET / body contains Mermaid.js")

local state_resp = http_get(port, "/api/state")
assert_true(state_resp:find("HTTP/1.1 200 OK", 1, true) ~= nil, "GET /api/state returned 200 OK")
assert_true(state_resp:find("Live Architecture Spec", 1, true) ~= nil, "GET /api/state includes current buffer markdown")
assert_true(state_resp:find("flowchart LR", 1, true) ~= nil, "GET /api/state includes Mermaid block")

web.stop(true)
assert_eq(web.is_running(), false, "web.stop() shut down server cleanly")

-- [Test 3] VS Code opener safety on unsaved buffer & public API wiring
print("\n[Test 3] VS Code opener & public API wiring")
assert_eq(type(sm.web_preview), "function", "sm.web_preview exported")
assert_eq(type(sm.web_preview_stop), "function", "sm.web_preview_stop exported")
assert_eq(type(sm.open_vscode), "function", "sm.open_vscode exported")
local ok_unsaved = web.open_in_vscode(bufnr)
assert_eq(ok_unsaved, false, "open_in_vscode safely declines unsaved unnamed buffer")

-- [Test 4] WezTerm (Windows & WSL), Kitty & Ghostty terminal graphics detection
print("\n[Test 4] WezTerm (Windows & WSL) / Kitty / Ghostty image preview detection")
local mpreview = require("super-markdown.mermaid.preview")
local orig_tp = vim.env.TERM_PROGRAM
local orig_wp = vim.env.WEZTERM_PANE
local orig_kp = vim.env.KITTY_PID

vim.env.KITTY_PID = nil
vim.env.TERM_PROGRAM = "WezTerm"
assert_eq(mpreview.detect_graphics_terminal(), "wezterm", "Detects WezTerm via TERM_PROGRAM")
local wez_cmd = mpreview.build_image_cmd("/tmp/diagram.png", 80, 30, "wezterm")
assert_true(wez_cmd ~= nil and #wez_cmd >= 3, "Builds valid WezTerm image display command (wezterm imgcat or OSC 1337)")

vim.env.TERM_PROGRAM = nil
vim.env.WEZTERM_PANE = "0"
assert_eq(mpreview.detect_graphics_terminal(), "wezterm", "Detects WezTerm in WSL via WEZTERM_PANE")

vim.env.WEZTERM_PANE = nil
vim.env.TERM_PROGRAM = "ghostty"
assert_eq(mpreview.detect_graphics_terminal(), "ghostty", "Detects Ghostty via TERM_PROGRAM")

vim.env.TERM_PROGRAM = orig_tp
vim.env.WEZTERM_PANE = orig_wp
vim.env.KITTY_PID = orig_kp

print(string.format("\n=== Web Preview & VS Code Suite: %d Passed, %d Failed ===\n", passed, failed))
if failed > 0 then
  vim.cmd("cquit 1")
end
