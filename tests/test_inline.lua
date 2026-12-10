vim.opt.runtimepath:prepend(vim.fn.expand("~/git/super-markdown.nvim"))
local in_script_mode = vim.tbl_contains(vim.v.argv or {}, "-l")
if not in_script_mode then
  vim.o.columns = 160
end

local sm = require("super-markdown")
sm.setup({
  render = {
    enabled = true,
    tables = {
      enabled = true,
      auto_align = true,
    },
  },
  mermaid = {
    enabled = true,
    inline = true,
  },
})

local passed = 0
local failed = 0

local function log(msg)
  io.write(tostring(msg) .. "\n")
end

local function assert_true(cond, msg)
  if cond then
    passed = passed + 1
    log("  [PASS] " .. msg)
  else
    failed = failed + 1
    log("  [FAIL] " .. msg)
  end
end

log("=== Testing Automated In-Line Rendering ===")

-- 1. Test Automated In-Line Table Rendering & Auto-Alignment
print("\n--- Test 1: Automated In-Line Table Auto-Alignment ---")
local tbl_buf = vim.api.nvim_create_buf(false, true)
local unaligned_raw = {
  "|Method|Path|Description|",
  "|:---|:---|---:|",
  "|POST|/v1/charges|100 req/min|",
  "|GET|/v1/charges/:id|500 req/min|",
}
vim.api.nvim_buf_set_lines(tbl_buf, 0, -1, false, unaligned_raw)

local render_mod = require("super-markdown.render")
render_mod.render(tbl_buf)

local extmarks = vim.api.nvim_buf_get_extmarks(tbl_buf, render_mod.get_namespace(), 0, -1, { details = true })
assert_true(#extmarks >= 10, "Extmarks populated across table cells and borders")

-- Verify buffer lines were NOT modified (pure in-line visual rendering)
local current_lines = vim.api.nvim_buf_get_lines(tbl_buf, 0, -1, false)
assert_true(current_lines[1] == unaligned_raw[1], "Raw buffer text preserved without unwanted edits")

-- Verify screen columns align
local win = vim.api.nvim_open_win(tbl_buf, true, { relative = "editor", width = 80, height = 8, row = 0, col = 0 })
vim.cmd("redraw")

local s1 = ""
local s3 = ""
for c = 1, 60 do
  s1 = s1 .. vim.fn.screenstring(1, c)
  s3 = s3 .. vim.fn.screenstring(3, c)
end

assert_true(s1:find("Method") ~= nil, "Screen contains Method header")
assert_true(s3:find("POST") ~= nil, "Screen contains POST row")
assert_true(s1:find("│") ~= nil, "Box border │ rendered in screen row 1")
assert_true(s3:find("│") ~= nil, "Box border │ rendered in screen row 3")
if vim.api.nvim_win_is_valid(win) then
  vim.api.nvim_win_close(win, true)
end

-- 2. Test Automated In-Line Mermaid Rendering
print("\n--- Test 2: Automated In-Line Mermaid Rendering ---")
local mmd_buf = vim.api.nvim_create_buf(false, true)
local mmd_raw = {
  "# Architecture",
  "```mermaid",
  "graph TD",
  "    A[Web Client] --> B{API Gateway}",
  "    B -->|Auth| C[(PostgreSQL)]",
  "    B -->|Cached| D[(Redis)]",
  "```",
  "Footer notes",
}
vim.api.nvim_buf_set_lines(mmd_buf, 0, -1, false, mmd_raw)

render_mod.render(mmd_buf)

local mmd_extmarks = vim.api.nvim_buf_get_extmarks(mmd_buf, render_mod.get_namespace(), 0, -1, { details = true })
local found_virt_lines = false
local found_badge = false

for _, em in ipairs(mmd_extmarks) do
  local details = em[4]
  if details.virt_lines and #details.virt_lines > 0 then
    found_virt_lines = true
  end
  if details.virt_text then
    for _, vt in ipairs(details.virt_text) do
      if vt[1]:find("Live In-Buffer", 1, true) or vt[1]:find("Mermaid", 1, true) then
        found_badge = true
      end
    end
  end
end

assert_true(found_badge, "Mermaid live render badge attached to code fence")
assert_true(found_virt_lines, "Mermaid diagram rendered automatically as virt_lines inside buffer")

-- 3. Test Sequence Diagram In-Line Rendering
print("\n--- Test 3: Automated In-Line Sequence Diagram ---")
local seq_buf = vim.api.nvim_create_buf(false, true)
local seq_raw = {
  "```mermaid",
  "sequenceDiagram",
  "    autonumber",
  "    actor User as Developer",
  "    participant IDE as Neovim",
  "    User->>IDE: Open markdown buffer",
  "    IDE-->>User: Auto-render table & mermaid inline",
  "```",
}
vim.api.nvim_buf_set_lines(seq_buf, 0, -1, false, seq_raw)
render_mod.render(seq_buf)

local seq_extmarks = vim.api.nvim_buf_get_extmarks(seq_buf, render_mod.get_namespace(), 0, -1, { details = true })
local seq_virt_lines = false
for _, em in ipairs(seq_extmarks) do
  local details = em[4]
  if details.virt_lines and #details.virt_lines > 0 then
    seq_virt_lines = true
  end
end
assert_true(seq_virt_lines, "Sequence diagram rendered automatically inline as virt_lines")

-- 4. Test Persistent TOC Sidebar
print("\n--- Test 4: Persistent TOC Sidebar Navigation ---")
local sidebar = require("super-markdown.toc.sidebar")
local doc_buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(doc_buf, 0, -1, false, {
  "# Architecture Overview",
  "High level architecture notes...",
  "## Database Design",
  "Schema definitions...",
  "### Redis Cache",
  "Cache eviction policies...",
  "# Deployment Pipeline",
})
vim.api.nvim_set_current_buf(doc_buf)

-- Open sidebar
sidebar.open()
assert_true(sidebar.is_open(), "TOC Sidebar toggled open as split")

-- Jump to 'Database Design' (line 3 in document)
sidebar.jump_to_heading(true)
assert_true(sidebar.is_open(), "TOC Sidebar remains open after jumping to heading")

-- Verify editor focus and line position
local current_win = vim.api.nvim_get_current_win()
local current_cursor = vim.api.nvim_win_get_cursor(current_win)
assert_true(current_cursor[1] >= 1, "Cursor positioned in editor buffer")

-- Toggle hide
sidebar.toggle()
assert_true(not sidebar.is_open(), "TOC Sidebar closes when toggled to hide")

-- Helper: capture visible screen line for a specific buffer line in a clean window
local function read_screen_line(buf, lnum, width)
  width = math.min(width or 140, vim.o.columns)
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(win, buf)
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].wrap = false
  vim.api.nvim_win_set_cursor(win, { lnum, 0 })
  vim.cmd("normal! zt")
  vim.cmd("redraw")
  local s = ""
  for c = 1, width do
    s = s .. vim.fn.screenstring(1, c)
  end
  return (s:gsub("%s+$", ""))
end

-- 5. Extensive Showcase Bullet & List Screen-Level Inline Rendering Verification
print("\n--- Test 5: Showcase Bullet & List Screen-Level Rendering (examples/showcase.md) ---")
local sc_path = vim.fn.expand("~/git/super-markdown.nvim/examples/showcase.md")
local sc_buf = vim.fn.bufadd(sc_path)
vim.fn.bufload(sc_buf)
local has_ts = false
if not in_script_mode then
  vim.cmd("syntax on")
  vim.bo[sc_buf].filetype = "markdown"
  has_ts = pcall(vim.treesitter.start, sc_buf, "markdown")
end
vim.api.nvim_win_set_buf(0, sc_buf)
render_mod.render(sc_buf, true)

local sc_lines = vim.api.nvim_buf_get_lines(sc_buf, 0, -1, false)
local showcase_expectations = {
  -- Section 1 checkboxes
  { raw = "- [ ] Unchecked task (press `<leader>mx` to check)", expect = "󰄱 Unchecked task (press <leader>mx to check)" },
  { raw = "- [x] Completed task with green checkmark", expect = "󰄵 Completed task with green checkmark" },
  { raw = "- [-] Canceled or postponed task", expect = "󰡖 Canceled or postponed task" },
  { raw = "- [/] Task currently in progress", expect = "󰄰 Task currently in progress" },
  { raw = "- [!] Urgent / high-priority item", expect = "󰀦 Urgent / high-priority item" },
  { raw = "- [?] Open question needing investigation", expect = "󰋽 Open question needing investigation" },
  -- Section 6 links in bullets
  { raw = "- Visit the [Official Neovim Documentation](https://neovim.io)", expect = "● Visit the 󰌹 Official Neovim Documentation" },
  -- Section 7 bullets
  { raw = "- Base heartbeat tick: 50ms interval", expect = "● Base heartbeat tick: 50ms interval" },
  { raw = "- Election timeout jitter: uniform `rand(150, 300)` ms", expect = "● Election timeout jitter: uniform rand(150, 300) ms" },
  -- Section 8.1 bullet markers, nesting, edge cases
  { raw = "- Standard dash bullet item", expect = "● Standard dash bullet item" },
  { raw = "* Standard asterisk bullet item", expect = "● Standard asterisk bullet item" },
  { raw = "+ Standard plus bullet item", expect = "● Standard plus bullet item" },
  { raw = "  - Level 2 nested bullet (2-space indent)", expect = "│ ○ Level 2 nested bullet (2-space indent)" },
  { raw = "    - Level 3 nested bullet (4-space indent)", expect = "│ │ ▪ Level 3 nested bullet (4-space indent)" },
  { raw = "      - Level 4 nested bullet (6-space indent)", expect = "│ │ │ ▫ Level 4 nested bullet (6-space indent)" },
  { raw = "        - Level 5 nested bullet wrapping icon cycle (8-space indent)", expect = "│ │ │ │ ● Level 5 nested bullet wrapping icon cycle (8-space indent)" },
  { raw = "-  Double space after dash marker", expect = "● Double space after dash marker" },
  { raw = "-   Triple space after dash marker", expect = "● Triple space after dash marker" },
  { raw = "- a", expect = "● a" },
  { raw = "- ab", expect = "● ab" },
  { raw = "- abc", expect = "● abc" },
  { raw = "- 🚀 Rocket launch at bullet start", expect = "● 🚀 Rocket launch at bullet start" },
  { raw = "- 日本語テスト multibyte bullet start", expect = "● 日本語テスト multibyte bullet start" },
  { raw = "- élan vital accented bullet start", expect = "● élan vital accented bullet start" },
  { raw = "- - Leading dash inside bullet text", expect = "● - Leading dash inside bullet text" },
  { raw = "- -- Double dash inside bullet text", expect = "● -- Double dash inside bullet text" },
  { raw = "- * Leading asterisk inside bullet text", expect = "● * Leading asterisk inside bullet text" },
  { raw = "- + Leading plus inside bullet text", expect = "● + Leading plus inside bullet text" },
  { raw = "- > Leading greater-than inside bullet text", expect = "● > Leading greater-than inside bullet text" },
  { raw = "- # Leading hash inside bullet text", expect = "● # Leading hash inside bullet text" },
  { raw = "- | Leading pipe inside bullet text", expect = "● | Leading pipe inside bullet text" },
  -- Section 8.2 key-value & inline formatting at bullet start
  { raw = "- **Key**: Standard bold key-value item", expect = "● Key: Standard bold key-value item" },
  { raw = "- **Key** - Dash-separated bold key-value item", expect = "● Key - Dash-separated bold key-value item" },
  { raw = "- **Key** : Spaced-colon bold key-value item", expect = "● Key : Spaced-colon bold key-value item" },
  { raw = "- **Key:** Colon inside bold markers", expect = has_ts and "● Key: Colon inside bold markers" or "● **Key:** Colon inside bold markers" },
  { raw = "- **A**: Single-character bold key", expect = "● A: Single-character bold key" },
  { raw = "- **AB**: Two-character bold key", expect = "● AB: Two-character bold key" },
  { raw = "- **Bold lead-in** followed by regular prose", expect = has_ts and "● Bold lead-in followed by regular prose" or "● **Bold lead-in** followed by regular prose" },
  { raw = "- *Italic start* followed by regular prose", expect = has_ts and "● Italic start followed by regular prose" or "● *Italic start* followed by regular prose" },
  { raw = "- _Underscore italic_ followed by regular prose", expect = has_ts and "● Underscore italic followed by regular prose" or "● _Underscore italic_ followed by regular prose" },
  { raw = "- __Double underscore bold__ followed by regular prose", expect = has_ts and "● Double underscore bold followed by regular prose" or "● __Double underscore bold__ followed by regular prose" },
  { raw = "- ~~Strikethrough start~~ followed by regular prose", expect = has_ts and "● Strikethrough start followed by regular prose" or "● ~~Strikethrough start~~ followed by regular prose" },
  { raw = "- `inline_code` at bullet start", expect = "● inline_code at bullet start" },
  { raw = "- ``double `backtick` code`` at bullet start", expect = "● double `backtick` code at bullet start" },
  { raw = "- `[literal_link](https://example.com)` preserved inside inline code", expect = "● [literal_link](https://example.com) preserved inside inline code" },
  { raw = "  - **Nested Key**: Nested key-value item with indent guide", expect = "│ ○ Nested Key: Nested key-value item with indent guide" },
  { raw = "    - **Deep Key** - Deep nested key-value item", expect = "│ │ ▪ Deep Key - Deep nested key-value item" },
  -- Section 8.3 links, single-char brackets & nested checkboxes
  { raw = "- [Official Neovim](https://neovim.io) link right after bullet", expect = "● 󰌹 Official Neovim link right after bullet" },
  { raw = "- [A](https://example.com/a) single-letter link must not be treated as a checkbox", expect = "● 󰌹 A single-letter link must not be treated as a checkbox" },
  { raw = "- [x](https://example.com/x) link labeled x must not be treated as a checkbox", expect = "● 󰌹 x link labeled x must not be treated as a checkbox" },
  { raw = "- [1] Numbered bracket citation must not be eaten as a checkbox", expect_any = {
    "● [1] Numbered bracket citation must not be eaten as a checkbox",
    "● 1 Numbered bracket citation must not be eaten as a checkbox", -- when markdown_inline TS conceals shortcut link brackets
  } },
  { raw = "- [a] Lettered bracket option must not be eaten as a checkbox", expect_any = {
    "● [a] Lettered bracket option must not be eaten as a checkbox",
    "● a Lettered bracket option must not be eaten as a checkbox", -- when markdown_inline TS conceals shortcut link brackets
  } },
  { raw = "- [ ] Top-level unchecked task", expect = "󰄱 Top-level unchecked task" },
  { raw = "  - [x] Nested completed task with indent guide", expect = "│ 󰄵 Nested completed task with indent guide" },
  { raw = "    - [/] Deep nested in-progress task", expect = "│ │ 󰄰 Deep nested in-progress task" },
  { raw = "      - [!] Deep nested urgent blocker", expect = "│ │ │ 󰀦 Deep nested urgent blocker" },
  { raw = "      - [?] Deep nested open question", expect = "│ │ │ 󰋽 Deep nested open question" },
  { raw = "      - [-] Deep nested canceled task", expect = "│ │ │ 󰡖 Deep nested canceled task" },
  -- Section 8.4 ordered lists, BDD steps & horizontal rules
  { raw = "1. First ordered item", expect = "1. First ordered item" },
  { raw = "2. **Ordered Key**: Key-value contrast inside ordered list", expect = "2. Ordered Key: Key-value contrast inside ordered list" },
  { raw = "  1. Nested ordered sub-item (2-space indent)", expect = "│ 1. Nested ordered sub-item (2-space indent)" },
  { raw = "    1. Deep nested ordered sub-item (4-space indent)", expect = "│ │ 1. Deep nested ordered sub-item (4-space indent)" },
  { raw = "10. Double-digit ordered list item", expect = "10. Double-digit ordered list item" },
  { raw = "- Given a markdown buffer with inline rendering enabled", expect = "● 󰄱 Given a markdown buffer with inline rendering enabled" },
  { raw = "- When bullets contain bold, code, links, or nested hierarchy", expect = "● 󰄱 When bullets contain bold, code, links, or nested hierarchy" },
  { raw = "- Then every character of every bullet renders intact", expect = "● 󰄵 Then every character of every bullet renders intact" },
  { raw = "- And no leading characters are ever eaten", expect = "●   ↳ And no leading characters are ever eaten" },
  { raw = "- But spaced horizontal rules still render as dividers", expect = "●   ↳ But spaced horizontal rules still render as dividers" },
}

local line_lookup = {}
for idx, l in ipairs(sc_lines) do
  if not line_lookup[l] then
    line_lookup[l] = idx
  end
end

for _, tc in ipairs(showcase_expectations) do
  local lnum = line_lookup[tc.raw]
  assert_true(lnum ~= nil, "Showcase contains line: " .. tc.raw)
  if lnum then
    local actual = read_screen_line(sc_buf, lnum, 130)
    local max_w = vim.o.columns
    local function matches_expected(got, want)
      if got == want then return true end
      -- In narrow 80-col script mode, long lines clip at max_w columns; verify exact prefix match
      if max_w < 130 and #got >= 60 and want:sub(1, #got) == got then
        return true
      end
      return false
    end
    if tc.expect_any then
      local matched = false
      for _, cand in ipairs(tc.expect_any) do
        if matches_expected(actual, cand) then matched = true break end
      end
      assert_true(
        matched,
        string.format("Showcase L%d renders intact (got %q)", lnum, actual)
      )
    else
      assert_true(
        matches_expected(actual, tc.expect),
        string.format("Showcase L%d renders intact (got %q, want %q)", lnum, actual, tc.expect)
      )
    end
  end
end

-- Verify spaced horizontal rules (- - - and * * *) do NOT get a stray bullet icon
for _, hr_raw in ipairs({ "- - -", "* * *" }) do
  local lnum = line_lookup[hr_raw]
  assert_true(lnum ~= nil, "Showcase contains horizontal rule: " .. hr_raw)
  if lnum then
    local actual = read_screen_line(sc_buf, lnum, 80)
    assert_true(actual:find("●", 1, true) == nil and actual:find("─", 1, true) ~= nil, "Horizontal rule '" .. hr_raw .. "' renders as clean divider without bullet")
  end
end

-- 6. Test Conceallevel (0, 1, 2), Concealcursor ("", "nc"), Tabs & Odd Indent
print("\n--- Test 6: Conceallevels, Cursor Reveal, Tabs & Odd Indentation ---")
local edge_buf = vim.api.nvim_create_buf(false, true)
if not in_script_mode then vim.bo[edge_buf].filetype = "markdown" end
vim.api.nvim_buf_set_lines(edge_buf, 0, -1, false, {
  "- Plain bullet item",
  " - Odd 1-space indent",
  "   - Odd 3-space indent",
  "-\tTab after dash",
  "\t- Tab indent bullet",
  "\t\t- Double tab indent bullet",
  "- [x] Checkbox clean reveal",
})
vim.api.nvim_win_set_buf(0, edge_buf)
render_mod.render(edge_buf, true)

-- conceallevel = 2
vim.wo[0].conceallevel = 2
vim.wo[0].concealcursor = "nc"
assert_true(read_screen_line(edge_buf, 1, 60) == "● Plain bullet item", "cl=2 renders clean bullet without eating chars")
assert_true(read_screen_line(edge_buf, 2, 60) == " ● Odd 1-space indent", "cl=2 odd 1-space indent preserves all chars")
assert_true(read_screen_line(edge_buf, 3, 60) == "│  ○ Odd 3-space indent", "cl=2 odd 3-space indent preserves all chars")
assert_true(read_screen_line(edge_buf, 4, 60) == "● Tab after dash", "cl=2 tab after dash normalizes cleanly without eating chars")
assert_true(read_screen_line(edge_buf, 5, 60):find("○ Tab indent bullet", 1, true) ~= nil, "cl=2 single tab indent renders sub-bullet without eating chars")
assert_true(read_screen_line(edge_buf, 6, 60):find("▪ Double tab indent bullet", 1, true) ~= nil, "cl=2 double tab indent renders level-3 bullet without eating chars")

-- conceallevel = 1
vim.wo[0].conceallevel = 1
assert_true(read_screen_line(edge_buf, 1, 60) == "● Plain bullet item", "cl=1 renders single bullet without extra shift or eaten chars")
assert_true(read_screen_line(edge_buf, 7, 60) == "󰄵 Checkbox clean reveal", "cl=1 renders checkbox cleanly")

-- conceallevel = 0 / raw reveal (e.g. insert mode or concealcursor='')
vim.wo[0].conceallevel = 0
assert_true(read_screen_line(edge_buf, 1, 60) == "- Plain bullet item", "cl=0 reveals raw bullet without duplicate '● - '")
assert_true(read_screen_line(edge_buf, 7, 60) == "- [x] Checkbox clean reveal", "cl=0 reveals raw checkbox without duplicate icon")

vim.wo[0].conceallevel = 2
vim.wo[0].concealcursor = ""
assert_true(read_screen_line(edge_buf, 1, 60) == "- Plain bullet item", "concealcursor='' cursor line reveals raw bullet cleanly")
assert_true(read_screen_line(edge_buf, 7, 60) == "- [x] Checkbox clean reveal", "concealcursor='' cursor line reveals raw checkbox cleanly")

-- 7. Test Immunity Against External Overlay & Treesitter Conceal Collisions
print("\n--- Test 7: Immunity Against External Overlays & Treesitter Conceals ---")
local col_buf = vim.api.nvim_create_buf(false, true)
if not in_script_mode then vim.bo[col_buf].filetype = "markdown" end
vim.api.nvim_buf_set_lines(col_buf, 0, -1, false, {
  "- Plain bullet text",
  "- **Bold Key**: Value text",
  "  - Nested bullet text",
})
vim.api.nvim_win_set_buf(0, col_buf)
render_mod.render(col_buf, true)
vim.wo[0].conceallevel = 2
vim.wo[0].concealcursor = "nc"

-- 7a. Simulate an external plugin (like render-markdown.nvim) placing a 2-col overlay at col 0
local ext_overlay_ns = vim.api.nvim_create_namespace("sim_external_overlay")
vim.api.nvim_buf_set_extmark(col_buf, ext_overlay_ns, 0, 0, {
  end_col = 2,
  virt_text = { { "● ", "Normal" } },
  virt_text_pos = "overlay",
  priority = 100,
})
local scr_with_overlay = read_screen_line(col_buf, 1, 60)
assert_true(
  scr_with_overlay == "● Plain bullet text",
  string.format("External 2-cell overlay at col 0 does NOT eat first two chars (got %q)", scr_with_overlay)
)
vim.api.nvim_buf_clear_namespace(col_buf, ext_overlay_ns, 0, -1)

-- 7b. Simulate nvim-treesitter list_marker_minus conceal="—" at priority 100
vim.api.nvim_buf_set_extmark(col_buf, ext_overlay_ns, 0, 0, {
  end_col = 1,
  conceal = "—",
  priority = 100,
})
local scr_with_ts_conceal = read_screen_line(col_buf, 1, 60)
assert_true(
  scr_with_ts_conceal == "● Plain bullet text",
  string.format("SuperMarkdown bullet (p=110) beats TS list_marker conceal (p=100) without eating chars (got %q)", scr_with_ts_conceal)
)
vim.api.nvim_buf_clear_namespace(col_buf, ext_overlay_ns, 0, -1)

-- 7c. Verify suppress_conflicting_renderers clears render-markdown.nvim namespace & invokes buf_disable
local fake_rm_ns = vim.api.nvim_create_namespace("render.markdown.nvim")
vim.api.nvim_buf_set_extmark(col_buf, fake_rm_ns, 0, 0, {
  end_col = 2,
  virt_text = { { "● ", "Normal" } },
  virt_text_pos = "overlay",
})
local rm_disabled = false
package.loaded["render-markdown"] = {
  buf_disable = function()
    rm_disabled = true
  end,
}
render_mod.render(col_buf, true)
package.loaded["render-markdown"] = nil
local remaining_rm = vim.api.nvim_buf_get_extmarks(col_buf, fake_rm_ns, 0, -1, {})
assert_true(rm_disabled, "suppress_conflicting_renderers called render-markdown.buf_disable()")
assert_true(#remaining_rm == 0, "suppress_conflicting_renderers cleared render.markdown.nvim extmarks")

-- 8. Test Preview Pane & Checkbox Tool Consistency on Single-Char Brackets
print("\n--- Test 8: Preview Pane & Checkbox Tool Consistency ---")
local pp_mod = require("super-markdown.preview_pane")
local pp_buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(pp_buf, 0, -1, false, {
  "- [A](https://example.com/a) link item",
  "- [1] numbered item",
  "- [x] real checked task",
})
local pp_lines = pp_mod.compile_document(pp_buf, 100)
local pp_joined = table.concat(pp_lines, "\n")
assert_true(pp_joined:find("• 󰌹 A link item", 1, true) ~= nil, "Preview pane preserves single-letter link [A](url) as bullet")
assert_true(pp_joined:find("• [1] numbered item", 1, true) ~= nil, "Preview pane preserves [1] citation as bullet")
assert_true(pp_joined:find("󰄵  real checked task", 1, true) ~= nil or pp_joined:find("󰄵 real checked task", 1, true) ~= nil, "Preview pane still renders real [x] task checkbox")

local cb_tool = require("super-markdown.tools.checkbox")
vim.api.nvim_win_set_buf(0, pp_buf)
vim.api.nvim_win_set_cursor(0, { 2, 0 })
cb_tool.toggle(false)
local toggled_num = vim.api.nvim_buf_get_lines(pp_buf, 1, 2, false)[1]
assert_true(toggled_num == "- [ ] [1] numbered item", "Checkbox toggle does not overwrite [1] citation (got " .. tostring(toggled_num) .. ")")

-- 9. Review Visual Cues Verification (Spec Status, Traceability, BDD, Risks, Fluff, Analyzer)
log("\n--- Test 9: Review Visual Cues End-to-End Verification ---")
local rev_buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(rev_buf, 0, -1, false, {
  "# Review Cue Spec",
  "> **Document Status**: `REVIEW`",
  "## 1. Requirements & Traceability",
  "- `@impl: lua/super-markdown/init.lua:1` and `@test: tests/run_all.lua:1`",
  "- **TC-01** & **API-02**: Validate contract",
  "- [x](https://example.com/x) link must NOT count as task",
  "- [x] Real completed task",
  "## 2. Scenarios & Risks",
  "### Scenario: Duplicate charge prevention",
  "Acceptance Criteria: Return cached response",
  "- Given an active customer",
  "- Then charge once for AC-01",
  "- Never run `rm -rf /data` during deploy",
  "- Certainly! It is important to note this works.",
})
vim.api.nvim_win_set_buf(0, rev_buf)
local analyzer = require("super-markdown.spec.analyzer")
analyzer.clear_cache(rev_buf)
render_mod.render(rev_buf, true)

local rev_ns = render_mod.get_namespace()
local function line_eol(buf, l1)
  local txt = ""
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, rev_ns, { l1 - 1, 0 }, { l1 - 1, -1 }, { details = true })) do
    if m[4].virt_text and m[4].virt_text_pos == "eol" then
      for _, vt in ipairs(m[4].virt_text) do txt = txt .. vt[1] end
    end
  end
  return txt
end

local st_eol = line_eol(rev_buf, 2)
assert_true(st_eol:find("<leader>mSd", 1, true) ~= nil, "Document Status badge advertises configured <leader>mSd keymap (got " .. st_eol .. ")")

local ref_eol = line_eol(rev_buf, 4)
local _, linked_cnt = ref_eol:gsub("linked", "")
assert_true(linked_cnt == 2, "Multiple @impl/@test tags on one line both show linked badges (got " .. ref_eol .. ")")

local req_marks = vim.api.nvim_buf_get_extmarks(rev_buf, rev_ns, { 4, 0 }, { 4, -1 }, { details = true })
local req_hl_cnt = 0
for _, m in ipairs(req_marks) do
  if m[4].hl_group == "SuperMarkdownSpecReqId" then req_hl_cnt = req_hl_cnt + 1 end
end
assert_true(req_hl_cnt == 2, "Both TC-01 and API-02 receive SuperMarkdownSpecReqId highlight")

local an = analyzer.analyze(rev_buf)
assert_true(an.totals.total_tasks == 1 and an.totals.checked == 1, "Analyzer does NOT count `- [x](url)` link as a task (total=" .. tostring(an.totals.total_tasks) .. ")")
assert_true(an.totals.scenarios >= 3, "Analyzer counts ### Scenario heading, Acceptance Criteria, and AC-01 (" .. tostring(an.totals.scenarios) .. ")")
assert_true(an.totals.risks == 1, "Fast risk matcher detects rm -rf (" .. tostring(an.totals.risks) .. ")")
assert_true(an.totals.fluff == 1, "Fast fluff matcher detects AI boilerplate (" .. tostring(an.totals.fluff) .. ")")

local scen_scr = read_screen_line(rev_buf, 9, 90)
assert_true(scen_scr:find("Scenario:  ", 1, true) == nil, "Scenario: heading does not have double space (" .. scen_scr .. ")")
local ac_scr = read_screen_line(rev_buf, 10, 90)
assert_true(ac_scr:find("Criteria:  ", 1, true) == nil, "Acceptance Criteria: line does not have double space (" .. ac_scr .. ")")

local risk_eol = line_eol(rev_buf, 13)
assert_true(risk_eol:find("DESTRUCTIVE OP", 1, true) ~= nil, "Risk radar renders DESTRUCTIVE OP badge")
local fluff_eol = line_eol(rev_buf, 14)
assert_true(fluff_eol:find("AI Fluff", 1, true) ~= nil, "Fluff radar renders AI Fluff badge")

log(string.format("\n=== Inline Test Results: %d Passed, %d Failed ===", passed, failed))
if failed > 0 then
  vim.cmd("cquit 1")
else
  vim.cmd("qall!")
end
