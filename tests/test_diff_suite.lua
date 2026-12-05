-- Test suite for SuperMarkdown rich git diff visualization, word diff, side-by-side split & review HUD
local sm = require("super-markdown")
sm.setup({})

local diff = require("super-markdown.spec.diff")
local highlights = require("super-markdown.highlights")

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

print("\n=== Running super-markdown.nvim Rich Diff Suite ===\n")

-- [Test 1] Blended Highlight Groups
print("[Test 1] Colorscheme-blended diff highlight groups")
highlights.setup()
for _, hl_name in ipairs({
  "SuperMarkdownDiffAddLine",
  "SuperMarkdownDiffAddWord",
  "SuperMarkdownDiffChangeLine",
  "SuperMarkdownDiffChangeWord",
  "SuperMarkdownDiffDeleteLine",
  "SuperMarkdownDiffDeleteWord",
  "SuperMarkdownDiffSignAdd",
  "SuperMarkdownDiffSignChange",
  "SuperMarkdownDiffSignDelete",
  "SuperMarkdownDiffBadgeAdd",
  "SuperMarkdownDiffBadgeChange",
  "SuperMarkdownDiffBadgeDelete",
}) do
  local hl = vim.api.nvim_get_hl(0, { name = hl_name })
  assert_true(hl ~= nil and next(hl) ~= nil, "Highlight group defined: " .. hl_name)
end

-- [Test 2] Word-level diff accuracy
print("\n[Test 2] Word-level prose diff")
local old_prose = "The timeout must be 30 seconds before retrying the request."
local new_prose = "The timeout must be 5 seconds before retrying the request."
local wd = diff.compute_word_diff(old_prose, new_prose)
assert_eq(#wd.old_spans, 1, "Single old word span detected")
assert_eq(#wd.new_spans, 1, "Single new word span detected")
assert_eq(old_prose:sub(wd.old_spans[1][1] + 1, wd.old_spans[1][2]), "30", "Old changed token is '30'")
assert_eq(new_prose:sub(wd.new_spans[1][1] + 1, wd.new_spans[1][2]), "5", "New changed token is '5'")

-- [Test 3] Line diff engine (add, change, delete)
print("\n[Test 3] Histogram line diff engine")
local old_doc = {
  "# Spec",
  "",
  "## 1. Auth",
  "Timeout is 30 seconds.",
  "Remove this legacy note.",
  "",
  "## 2. Storage",
  "Uses Postgres.",
}
local new_doc = {
  "# Spec",
  "",
  "## 1. Auth",
  "Timeout is 5 seconds.",
  "",
  "## 2. Storage",
  "Uses Postgres.",
  "Added Redis cache layer.",
}
local hunks, stats = diff.diff_lines(old_doc, new_doc)
assert_true(#hunks >= 2, "Detected multiple hunks (" .. #hunks .. ")")
assert_eq(stats.added, 1, "Added count is 1")
assert_true(stats.modified >= 1, "Modified count >= 1")

-- [Test 4] In-buffer extmarks (line tint + word highlight + ghost lines) against a real temp git repo
print("\n[Test 4] In-buffer rich diff extmarks & inline toggle")
local tmp_dir = vim.fn.tempname()
vim.fn.mkdir(tmp_dir, "p")
local spec_file = tmp_dir .. "/SPEC.md"
vim.fn.writefile(old_doc, spec_file)
vim.fn.system(string.format("git -C %s init -q && git -C %s config user.email test@test && git -C %s config user.name test && git -C %s add SPEC.md && git -C %s commit -q -m init",
  vim.fn.shellescape(tmp_dir), vim.fn.shellescape(tmp_dir), vim.fn.shellescape(tmp_dir), vim.fn.shellescape(tmp_dir), vim.fn.shellescape(tmp_dir)))

vim.cmd("edit " .. vim.fn.fnameescape(spec_file))
local bufnr = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, new_doc)

diff.render(bufnr)
assert_true(diff.is_enabled(bufnr), "Diff mode enabled on buffer")

local ns = vim.api.nvim_create_namespace("super_markdown_spec_diff")
local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
local has_line_hl = false
local has_word_hl = false
local has_ghost_virt_lines = false
for _, m in ipairs(marks) do
  local d = m[4] or {}
  if d.line_hl_group == "SuperMarkdownDiffAddLine" or d.line_hl_group == "SuperMarkdownDiffChangeLine" then
    has_line_hl = true
  end
  if d.hl_group == "SuperMarkdownDiffChangeWord" then
    has_word_hl = true
  end
  if d.virt_lines and #d.virt_lines > 0 then
    has_ghost_virt_lines = true
  end
end
assert_true(has_line_hl, "Applied full-line tinted background highlight")
assert_true(has_word_hl, "Applied word-level highlight on modified line")
assert_true(has_ghost_virt_lines, "Rendered inline ghost previous/deleted lines")

-- Toggle inline deleted lines off
local next_inline = diff.toggle_inline_deleted(bufnr)
assert_eq(next_inline, false, "toggle_inline_deleted turned off inline ghost lines")
local marks_after = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
local ghost_after = false
for _, m in ipairs(marks_after) do
  local d = m[4] or {}
  if d.virt_lines and #d.virt_lines > 0 then
    ghost_after = true
  end
end
assert_eq(ghost_after, false, "Ghost lines hidden on modified hunks when inline toggle is off")

-- [Test 5] Upgraded Diff HUD shows both '-' and '+' lines
print("\n[Test 5] Upgraded Diff Review HUD")
diff.open_diff_dashboard(bufnr)
local hud_buf = vim.api.nvim_get_current_buf()
local hud_lines = vim.api.nvim_buf_get_lines(hud_buf, 0, -1, false)
local hud_text = table.concat(hud_lines, "\n")
assert_true(hud_text:find("%- Timeout is 30 seconds", 1) ~= nil, "HUD displays removed '-' line")
assert_true(hud_text:find("%+ Timeout is 5 seconds", 1) ~= nil, "HUD displays added '+' line")
assert_true(hud_text:find("[a]: Approve", 1, true) ~= nil, "HUD footer advertises [a]: Approve")
assert_true(hud_text:find("[s]: Side-by-Side", 1, true) ~= nil, "HUD footer advertises [s]: Side-by-Side")
vim.api.nvim_win_close(0, true)

-- [Test 6] Rendered Side-by-Side Diff Split open & clean close
print("\n[Test 6] Rendered Side-by-Side Diff Split")
local tabs_before = #vim.api.nvim_list_tabpages()
local sess = diff.open_diff_split(bufnr, "HEAD")
assert_true(sess ~= nil, "Side-by-side diff session created")
assert_eq(#vim.api.nvim_list_tabpages(), tabs_before + 1, "Opened dedicated diff tab")
assert_true(vim.wo[sess.base_win].diff, "Left base window has diff mode enabled")
assert_true(vim.wo[sess.source_win].diff, "Right working window has diff mode enabled")
assert_eq(vim.bo[sess.base_buf].filetype, "markdown", "Left base buffer has markdown filetype for rendering")

local closed = diff.close_diff_split(sess.tab)
assert_eq(closed, true, "Side-by-side diff closed cleanly")
assert_eq(#vim.api.nvim_list_tabpages(), tabs_before, "Diff tab cleaned up")
assert_true(not vim.api.nvim_buf_is_valid(sess.base_buf), "Scratch base buffer deleted")

-- Cleanup temp repo
vim.fn.delete(tmp_dir, "rf")

print(string.format("\n=== Rich Diff Suite: %d Passed, %d Failed ===\n", passed, failed))
if failed > 0 then
  vim.cmd("cquit 1")
end
