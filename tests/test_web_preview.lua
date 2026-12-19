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
assert_true(html:find("prepareSvg", 1, true) ~= nil, "HTML normalizes Mermaid SVG viewBox dimensions for crisp vector zoom")
assert_true(html:find("htmlLabels: false", 1, true) ~= nil, "HTML configures pure vector SVG Mermaid labels (no foreignObject)")
assert_true(html:find("cloneSvgWithScopedIds", 1, true) ~= nil, "HTML scopes Mermaid SVG root & marker IDs for zoom mode")
assert_true(html:find("scopeSvgIds", 1, true) ~= nil, "HTML scopes inline & fallback Mermaid SVG IDs to avoid collisions")
assert_true(html:find("mermaid-viewport", 1, true) ~= nil, "HTML isolates Mermaid SVG viewport from toolbar")
assert_true(html:find("modal-download-svg", 1, true) ~= nil, "HTML includes vector SVG download in zoom modal")
assert_true(html:find("/api/mermaid.svg", 1, true) ~= nil, "HTML includes local mmdc SVG fallback endpoint")
assert_true(html:find("modal-stage", 1, true) ~= nil, "HTML includes full-viewport modal stage for zoom & pan")
assert_true(html:find("mermaid-toolbar", 1, true) ~= nil, "HTML includes inline diagram zoom toolbar")
assert_true(html:find("toggleWide", 1, true) ~= nil, "HTML includes Wide layout toggle")
assert_true(html:find("layout-switch", 1, true) ~= nil, "HTML includes Center/Wide/Full layout switcher")
assert_true(html:find("btn-layout-centered", 1, true) ~= nil, "HTML includes Center layout button")
assert_true(html:find("btn-layout-wide", 1, true) ~= nil, "HTML includes Wide layout button")
assert_true(html:find("btn-layout-full", 1, true) ~= nil, "HTML includes Full screen width layout button")
assert_true(html:find("setLayout('full')", 1, true) ~= nil, "HTML wires Full width layout click handler")
assert_true(html:find("max-width: none;", 1, true) ~= nil, "HTML CSS supports true full-screen width layout")
assert_true(html:find("refitAllMermaidDiagrams", 1, true) ~= nil, "HTML refits Mermaid diagrams on layout switch")
assert_true(html:find("/api/layout", 1, true) ~= nil, "HTML syncs layout choice with /api/layout endpoint")
assert_true(html:find('data-default-layout="centered"', 1, true) ~= nil, "HTML defaults to centered layout when configured")
assert_true(html:find('id="toc-resizer"', 1, true) ~= nil, "HTML includes draggable TOC sidebar resizer handle")
assert_true(html:find("setupTocResizer", 1, true) ~= nil, "HTML includes TOC sidebar resize drag/keyboard logic")
assert_true(html:find("setTocWidth", 1, true) ~= nil, "HTML includes setTocWidth helper with localStorage persistence")
assert_true(html:find("super-markdown-toc-width", 1, true) ~= nil, "HTML persists browser TOC width in localStorage")
assert_true(html:find('id="toc-filter"', 1, true) ~= nil, "HTML includes quick filter input at top of TOC")
assert_true(html:find('id="toc-list"', 1, true) ~= nil, "HTML includes dedicated scrollable TOC list container")
assert_true(html:find("filterToc", 1, true) ~= nil, "HTML includes live filterToc() function")
assert_true(html:find("clearTocFilter", 1, true) ~= nil, "HTML includes clearTocFilter() action")
assert_true(html:find('id="theme-select"', 1, true) ~= nil, "HTML includes reading theme selector dropdown")
assert_true(html:find('data-theme="sepia"', 1, true) ~= nil, "HTML includes Warm Sepia reading theme CSS")
assert_true(html:find('data-theme="solarized-light"', 1, true) ~= nil, "HTML includes Solarized Light reading theme CSS")
assert_true(html:find('data-theme="nord"', 1, true) ~= nil, "HTML includes Nord reading theme CSS")
assert_true(html:find('data-theme="gruvbox"', 1, true) ~= nil, "HTML includes Gruvbox Dark reading theme CSS")
assert_true(html:find('data-theme="catppuccin"', 1, true) ~= nil, "HTML includes Catppuccin Mocha reading theme CSS")
assert_true(html:find('data-theme="high-contrast"', 1, true) ~= nil, "HTML includes High Contrast reading theme CSS")
assert_true(html:find("MERMAID_THEMES", 1, true) ~= nil, "HTML includes per-theme Mermaid diagram palettes")
assert_true(html:find("/api/theme", 1, true) ~= nil, "HTML syncs theme selection with /api/theme endpoint")
assert_true(html:find("highlight.min.js", 1, true) ~= nil, "HTML includes Highlight.js for color syntax highlighting")
assert_true(html:find("highlightMermaidSource", 1, true) ~= nil, "HTML includes color syntax highlighter for Mermaid source")
assert_true(html:find("themeVariables", 1, true) ~= nil, "HTML configures rich color themeVariables for Mermaid diagrams")
assert_true(html:find("mermaid-source-drawer", 1, true) ~= nil, "HTML includes toggleable Mermaid color source drawer")
assert_true(html:find("diff-base-select", 1, true) ~= nil, "HTML includes branch/HEAD diff base selector")
assert_true(html:find("toggleChangesOnly", 1, true) ~= nil, "HTML includes Changes Only focus toggle")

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
assert_true(state_resp:find("diff_base", 1, true) ~= nil, "GET /api/state includes diff_base")
assert_true(state_resp:find("diff_branches", 1, true) ~= nil, "GET /api/state includes diff_branches")
assert_true(state_resp:find('"layout":%s*"centered"') ~= nil, "GET /api/state includes active layout")

local layout_full_resp = http_get(port, "/api/layout?mode=full")
assert_true(layout_full_resp:find("HTTP/1.1 200 OK", 1, true) ~= nil, "GET /api/layout?mode=full returned 200 OK")
assert_true(layout_full_resp:find('"layout":%s*"full"') ~= nil, "GET /api/layout?mode=full echoed active layout 'full'")
assert_eq(web.get_layout(), "full", "web.get_layout() updated to 'full' via HTTP API")

local state_after_layout = http_get(port, "/api/state")
assert_true(state_after_layout:find('"layout":%s*"full"') ~= nil, "GET /api/state reflects updated 'full' layout immediately")

local full_root_resp = http_get(port, "/")
assert_true(full_root_resp:find('class="layout-full wide"', 1, true) ~= nil, "GET / renders initial full-width body class when layout='full'")

local layout_bad_resp = http_get(port, "/api/layout?mode=invalid")
assert_true(layout_bad_resp:find("HTTP/1.1 400 Bad Request", 1, true) ~= nil, "Invalid /api/layout mode returns 400 Bad Request")
web.set_layout("centered", { silent = true })

local theme_sepia_resp = http_get(port, "/api/theme?name=sepia")
assert_true(theme_sepia_resp:find("HTTP/1.1 200 OK", 1, true) ~= nil, "GET /api/theme?name=sepia returned 200 OK")
assert_true(theme_sepia_resp:find('"theme":%s*"sepia"') ~= nil, "GET /api/theme?name=sepia echoed active theme 'sepia'")
assert_eq(web.get_theme(), "sepia", "web.get_theme() updated to 'sepia' via HTTP API")

local state_after_theme = http_get(port, "/api/state")
assert_true(state_after_theme:find('"theme":%s*"sepia"') ~= nil, "GET /api/state reflects updated 'sepia' theme immediately")

local sepia_root_resp = http_get(port, "/")
assert_true(sepia_root_resp:find('data-theme="sepia"', 1, true) ~= nil, "GET / renders data-theme='sepia' when active")
assert_true(sepia_root_resp:find('class="layout-centered light"', 1, true) ~= nil, "GET / marks light class for light/paper reading themes")

local theme_bad_resp = http_get(port, "/api/theme?name=nonexistent")
assert_true(theme_bad_resp:find("HTTP/1.1 400 Bad Request", 1, true) ~= nil, "Invalid /api/theme name returns 400 Bad Request")
web.set_theme("auto", { silent = true })

local base_resp = http_get(port, "/api/diff_base?ref=HEAD")
assert_true(base_resp:find("HTTP/1.1 200 OK", 1, true) ~= nil, "GET /api/diff_base?ref=HEAD returned 200 OK")
assert_true(base_resp:find('"base_ref":%s*"HEAD"') ~= nil, "GET /api/diff_base echoed requested base_ref")

local empty_svg_resp = http_get(port, "/api/mermaid.svg?theme=dark")
assert_true(empty_svg_resp:find("HTTP/1.1 400 Bad Request", 1, true) ~= nil, "Empty /api/mermaid.svg request returns 400 Bad Request")

web.stop(true)
assert_eq(web.is_running(), false, "web.stop() shut down server cleanly")

-- [Test 3] VS Code opener safety on unsaved buffer & public API wiring
print("\n[Test 3] VS Code opener & public API wiring")
assert_eq(type(sm.web_preview), "function", "sm.web_preview exported")
assert_eq(type(sm.web_preview_external), "function", "sm.web_preview_external exported")
assert_eq(type(sm.web_preview_layout), "function", "sm.web_preview_layout exported")
assert_eq(type(sm.web_preview_theme), "function", "sm.web_preview_theme exported")
assert_eq(type(sm.web_preview_close), "function", "sm.web_preview_close exported")
assert_eq(type(sm.web_preview_stop), "function", "sm.web_preview_stop exported")
assert_eq(type(sm.open_vscode), "function", "sm.open_vscode exported")
local ok_unsaved = web.open_in_vscode(bufnr)
assert_eq(ok_unsaved, false, "open_in_vscode safely declines unsaved unnamed buffer")

-- [Test 3.5] In-Neovim terminal browser detection, command building & split lifecycle
print("\n[Test 3.5] In-Neovim terminal browser (Carbonyl) split lifecycle")
local detected_bin = web.detect_terminal_browser()
assert_true(detected_bin ~= nil and detected_bin:find("carbonyl", 1, true) ~= nil, "Detects installed carbonyl binary: " .. tostring(detected_bin))
local built_cmd = web.build_terminal_browser_cmd("http://127.0.0.1:9999/", {
  terminal_browser_args = { "--fps=30" },
})
assert_true(built_cmd ~= nil and #built_cmd == 3, "Builds command with extra args + URL")
assert_eq(built_cmd[2], "--fps=30", "Includes custom terminal_browser_args")
assert_eq(built_cmd[3], "http://127.0.0.1:9999/", "Appends preview URL as final argument")

local orig_win = vim.api.nvim_get_current_win()
local p2, u2 = web.start(bufnr, {
  in_nvim = true,
  split = "vsplit",
  terminal_browser = "sh",
  terminal_browser_args = { "-c", "sleep 2; true" },
})
assert_true(p2 ~= nil and u2 ~= nil, "Started server with in-Neovim terminal split")
assert_eq(web.is_terminal_open(), true, "In-Neovim terminal browser split is open")
assert_eq(vim.api.nvim_get_current_win(), orig_win, "Focus stays in source markdown editor window")
local wins_after_open = #vim.api.nvim_tabpage_list_wins(0)
-- Calling start again should reuse existing split rather than opening another window
web.start(bufnr, {
  in_nvim = true,
  split = "vsplit",
  terminal_browser = "sh",
  terminal_browser_args = { "-c", "sleep 2; true" },
})
assert_eq(#vim.api.nvim_tabpage_list_wins(0), wins_after_open, "Reuses existing terminal browser split")
web.stop(true)
assert_eq(web.is_terminal_open(), false, "web.stop() closes in-Neovim terminal browser split")
assert_eq(web.is_running(), false, "web.stop() stops HTTP server")

-- [Test 3.6] Configurable preview modes via setup() & runtime switching
print("\n[Test 3.6] Configurable preview modes via setup() (full browser vs built-in split)")
local preview_pane = require("super-markdown.preview_pane")
sm.setup({
  web_preview = { open_in = "builtin" },
  preview_pane = { mode = "builtin" },
})
vim.api.nvim_set_current_buf(bufnr)
web.start(bufnr, { open_browser = true })
assert_eq(preview_pane.is_open(), true, "web_preview.open_in='builtin' opens built-in Neovim split preview")
preview_pane.close()
assert_eq(preview_pane.is_open(), false, "Built-in Neovim split preview closed cleanly")

assert_eq(web.set_open_in("nvim"), "nvim", "set_open_in('nvim') sets in-Neovim Carbonyl mode")
assert_eq(web.set_open_in("external"), "external", "set_open_in('external') sets external browser mode")
assert_eq(web.set_open_in("builtin"), "builtin", "set_open_in('builtin') sets built-in split preview mode")
assert_eq(web.set_open_in("cycle"), "external", "set_open_in('cycle') cycles builtin -> external")
sm.setup({
  web_preview = { layout = "full" },
})
assert_eq(web.get_layout(), "full", "setup() accepts web_preview.layout = 'full'")
assert_eq(web.set_layout("centered", { silent = true }), "centered", "set_layout('centered') sets centered layout")
assert_eq(web.set_layout("cycle", { silent = true }), "wide", "set_layout('cycle') cycles centered -> wide")
assert_eq(web.set_layout("cycle", { silent = true }), "full", "set_layout('cycle') cycles wide -> full")
assert_eq(web.set_layout("cycle", { silent = true }), "centered", "set_layout('cycle') cycles full -> centered")
sm.setup({
  web_preview = { theme = "nord" },
})
assert_eq(web.get_theme(), "nord", "setup() accepts web_preview.theme = 'nord'")
assert_eq(web.set_theme("sepia", { silent = true }), "sepia", "set_theme('sepia') sets Warm Sepia theme")
assert_eq(web.set_theme("solarized-light", { silent = true }), "solarized-light", "set_theme('solarized-light') sets Solarized Light")
assert_eq(web.set_theme("gruvbox", { silent = true }), "gruvbox", "set_theme('gruvbox') sets Gruvbox Dark")
assert_eq(web.set_theme("catppuccin", { silent = true }), "catppuccin", "set_theme('catppuccin') sets Catppuccin Mocha")
assert_eq(web.set_theme("high-contrast", { silent = true }), "high-contrast", "set_theme('high-contrast') sets High Contrast")
assert_eq(web.set_theme("cycle", { silent = true }), "dark", "set_theme('cycle') wraps high-contrast -> dark")
sm.setup({})
assert_eq(require("super-markdown.config").options.web_preview.open_in, "external", "Default web_preview.open_in is 'external' for crisp vector SVGs")
assert_eq(require("super-markdown.config").options.web_preview.layout, "centered", "Default web_preview.layout is 'centered'")
assert_eq(require("super-markdown.config").options.web_preview.theme, "auto", "Default web_preview.theme is 'auto'")

-- [Test 3.65] Resizable Neovim TOC sidebar (width API, resize delta, reset, divider update)
print("\n[Test 3.65] Resizable Neovim TOC sidebar")
local toc_sidebar = require("super-markdown.toc.sidebar")
assert_eq(type(sm.toc_sidebar_width), "function", "sm.toc_sidebar_width exported")
assert_eq(type(sm.toc_sidebar_resize), "function", "sm.toc_sidebar_resize exported")
vim.o.columns = 160
vim.api.nvim_set_current_buf(bufnr)
toc_sidebar.open({ focus_sidebar = true })
assert_eq(toc_sidebar.is_open(), true, "TOC sidebar opened for resize test")
local orig_toc_w = toc_sidebar.get_width()
local widened_w = toc_sidebar.resize(8, { silent = true })
assert_eq(widened_w, orig_toc_w + 8, "toc_sidebar.resize(+8) widens TOC sidebar")
assert_eq(vim.api.nvim_win_get_width(toc_sidebar.get_window()), widened_w, "TOC sidebar window width matches resized width")
local narrowed_w = toc_sidebar.resize(-4, { silent = true })
assert_eq(narrowed_w, widened_w - 4, "toc_sidebar.resize(-4) narrows TOC sidebar")
local explicit_w = toc_sidebar.set_width(48, { silent = true })
assert_eq(explicit_w, 48, "toc_sidebar.set_width(48) sets exact column width")
local div_line = vim.api.nvim_buf_get_lines(toc_sidebar.get_buf(), 1, 2, false)[1]
assert_eq(vim.fn.strdisplaywidth(div_line), 48, "TOC sidebar divider updates to match resized width")
local reset_w = toc_sidebar.set_width("reset", { silent = true })
assert_eq(reset_w, 36, "toc_sidebar.set_width('reset') restores default 36 columns")
toc_sidebar.close()

-- [Test 3.66] Neovim TOC sidebar quick filter (multi-token match, header count, clear)
print("\n[Test 3.66] Neovim TOC sidebar quick filter")
local filter_buf = vim.api.nvim_create_buf(true, false)
vim.bo[filter_buf].filetype = "markdown"
vim.api.nvim_buf_set_lines(filter_buf, 0, -1, false, {
  "# System Overview",
  "## Authentication & JWT Tokens",
  "### Token Refresh Flow",
  "## Database Schema",
  "## Deployment Runbook",
})
vim.api.nvim_set_current_buf(filter_buf)
toc_sidebar.open({ focus_sidebar = true })
assert_eq(#toc_sidebar.get_visible_items(), 5, "All 5 headings visible before filtering")
toc_sidebar.set_filter("token")
assert_eq(toc_sidebar.get_filter(), "token", "get_filter() returns active query")
assert_eq(#toc_sidebar.get_visible_items(), 2, "Filter 'token' matches 2 headings")
local f_hdr = vim.api.nvim_buf_get_lines(toc_sidebar.get_buf(), 0, 1, false)[1]
assert_true(f_hdr:find("Filter: token (2/5)", 1, true) ~= nil, "Header displays active filter and match count")
toc_sidebar.set_filter("auth jwt")
assert_eq(#toc_sidebar.get_visible_items(), 1, "Multi-token filter 'auth jwt' narrows to 1 heading")
toc_sidebar.set_filter("nonexistent")
assert_eq(#toc_sidebar.get_visible_items(), 0, "Unmatched filter yields 0 visible items")
local empty_line = vim.api.nvim_buf_get_lines(toc_sidebar.get_buf(), 2, 3, false)[1]
assert_true(empty_line:find("No matching headings", 1, true) ~= nil, "Shows empty state when no headings match")
toc_sidebar.clear_filter()
assert_eq(toc_sidebar.get_filter(), "", "clear_filter() resets active query")
assert_eq(#toc_sidebar.get_visible_items(), 5, "All 5 headings restored after clearing filter")
toc_sidebar.close()
vim.api.nvim_set_current_buf(bufnr)

-- [Test 3.7] Browser-only mode (full-window in-Neovim browser + toggle editor split + safe close)
print("\n[Test 3.7] Browser-only mode (full-window in-Neovim browser)")
assert_eq(type(sm.web_preview_only), "function", "sm.web_preview_only exported")
assert_eq(type(sm.web_preview_toggle_only), "function", "sm.web_preview_toggle_only exported")
vim.api.nvim_set_current_buf(bufnr)
local p3, u3 = web.start_only(bufnr, {
  terminal_browser = "sh",
  terminal_browser_args = { "-c", "sleep 2; true" },
})
assert_true(p3 ~= nil and u3 ~= nil, "Started server in browser-only mode")
assert_eq(web.is_terminal_open(), true, "Terminal browser is open in only-mode")
assert_eq(web.is_only_mode(), true, "is_only_mode() is true (single window in tab)")
assert_eq(#vim.api.nvim_tabpage_list_wins(0), 1, "Only 1 window visible in browser-only mode")

-- Toggle editor split back on
web.toggle_only(bufnr)
assert_eq(web.is_only_mode(), false, "toggle_only() restores side-by-side editor split")
assert_eq(#vim.api.nvim_tabpage_list_wins(0), 2, "2 windows visible after restoring editor")

-- Toggle back to browser-only
web.toggle_only(bufnr)
assert_eq(web.is_only_mode(), true, "toggle_only() returns to browser-only mode")
assert_eq(#vim.api.nvim_tabpage_list_wins(0), 1, "Back to 1 window in browser-only mode")

-- Closing browser in only-mode safely restores source markdown buffer
web.stop(true)
assert_eq(web.is_terminal_open(), false, "Browser closed cleanly from only-mode")
assert_eq(vim.api.nvim_get_current_buf(), bufnr, "Source markdown buffer restored after closing only-mode browser")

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
