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

-- [Test 7] Git Index Hunk Staging & Unstaging (Coupled with Git)
print("\n[Test 7] Git Index Hunk Staging & Unstaging")
-- Start from clean committed state with 2 separate hunks
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, new_doc)
vim.cmd("silent! write!")
diff.invalidate_cache(bufnr)
diff.render(bufnr, { base_ref = "index" })

local idx_hunks_before = diff.compute_diff(bufnr, "index")
assert_eq(#idx_hunks_before, 2, "2 unreviewed hunks vs git index before staging")

-- Stage ONLY the first hunk (Auth section, L4) into git index
local staged_ok = diff.accept_hunk_at_cursor(bufnr, 4, { no_advance = true, silent = true })
assert_eq(staged_ok, true, "accept_hunk_at_cursor stages hunk into git index")

local idx_hunks_after = diff.compute_diff(bufnr, "index")
assert_eq(#idx_hunks_after, 1, "1 unreviewed hunk remains vs git index after staging first hunk")

local staged_sum = diff.get_staged_summary(bufnr)
assert_true(staged_sum ~= nil and staged_sum.hunk_count == 1, "get_staged_summary reports 1 staged hunk vs HEAD")

-- Verify git itself sees the staged change in `git diff --cached`
local git_cached = vim.fn.system(string.format("git -C %s diff --cached -- SPEC.md", vim.fn.shellescape(tmp_dir)))
assert_true(git_cached:find("Timeout is 5 seconds", 1, true) ~= nil, "git diff --cached contains staged hunk")
assert_true(git_cached:find("Added Redis cache layer", 1, true) == nil, "git diff --cached does NOT contain unstaged second hunk")

-- Unstage the first hunk back to the unreviewed queue
local unstaged_ok = diff.unstage_hunk_at_cursor(bufnr, 4, { silent = true })
assert_eq(unstaged_ok, true, "unstage_hunk_at_cursor removes hunk from git index")
local idx_hunks_restored = diff.compute_diff(bufnr, "index")
assert_eq(#idx_hunks_restored, 2, "2 unreviewed hunks restored after unstaging")
local staged_sum_after = diff.get_staged_summary(bufnr)
assert_true(staged_sum_after ~= nil and staged_sum_after.hunk_count == 0, "0 staged hunks after unstaging")

-- [Test 8] Section-Level Stage & Revert
print("\n[Test 8] Section-Level Stage & Revert")
local sec_staged = diff.accept_section_at_cursor(bufnr, 3) -- ## 1. Auth
assert_eq(sec_staged, 1, "accept_section_at_cursor staged 1 hunk in Auth section")
assert_eq(#diff.compute_diff(bufnr, "index"), 1, "Only Storage section hunk remains unreviewed")

local sec_reverted = diff.revert_section_at_cursor(bufnr, 6) -- ## 2. Storage
assert_eq(sec_reverted, 1, "revert_section_at_cursor reverted 1 hunk in Storage section")
assert_eq(#diff.compute_diff(bufnr, "index"), 0, "0 unreviewed hunks remain after reverting Storage section")

-- [Test 9] Untracked New Spec File Diffing & Staging
print("\n[Test 9] Untracked New Spec File Diffing & Staging")
local new_spec_file = tmp_dir .. "/NEW_SPEC.md"
vim.fn.writefile({ "# New Feature", "", "## Goals", "REQ-01: Must support OAuth2." }, new_spec_file)
vim.cmd("edit " .. vim.fn.fnameescape(new_spec_file))
local new_buf = vim.api.nvim_get_current_buf()
diff.invalidate_cache(new_buf)
local untracked_hunks, untracked_stats = diff.compute_diff(new_buf, "index")
assert_eq(#untracked_hunks, 1, "Untracked new spec shows 1 added hunk vs git index")
assert_eq(untracked_stats.added, 4, "Untracked new spec reports all 4 lines added")
local stage_new_ok = diff.accept_hunk_at_cursor(new_buf, 1, { no_advance = true, silent = true })
assert_eq(stage_new_ok, true, "Untracked new spec hunk stages cleanly via git add -N + git apply --cached")
assert_eq(#diff.compute_diff(new_buf, "index"), 0, "Untracked new spec has 0 unreviewed hunks after staging")

-- [Test 10] Similarity-Paired Word Diff (Noisy Reflow Prevention)
print("\n[Test 10] Similarity-Paired Word Diff")
local paired = diff.pair_word_diffs(
  { "The timeout must be 30 seconds for API calls." },
  { "- Brand new unrelated bullet about logging.", "The timeout must be 5 seconds for API calls." }
)
assert_true(paired.new_wd[1] == nil, "Unrelated inserted bullet is NOT cross-paired with old timeout line")
assert_true(paired.new_wd[2] ~= nil and #paired.new_wd[2].new_spans == 1, "Matching line 2 IS paired with old line 1")

-- [Test 11] Semantic Hunk Classification & Added/Deleted Section Detection
print("\n[Test 11] Semantic Classification & Added/Deleted Sections")
local req_sem = diff.classify_hunk({ start_line = 1, end_line = 1, new_lines = { "REQ-12: Service MUST validate JWT." }, old_lines = {} }, nil, {})
assert_eq(req_sem.category, "REQ", "REQ-12 / MUST classified as REQ")
local risk_sem = diff.classify_hunk({ start_line = 1, end_line = 1, new_lines = { "Run database migration to drop table legacy_tokens." }, old_lines = {} }, nil, {})
assert_eq(risk_sem.category, "RISK", "Migration/drop table classified as RISK")
local diag_sem = diff.classify_hunk({ start_line = 5, end_line = 6, new_lines = { "A --> B" }, old_lines = {} }, nil, { { s = 4, e = 8 } })
assert_eq(diag_sem.category, "DIAGRAM", "Mermaid range classified as DIAGRAM")
local tbl_sem = diff.classify_hunk({ start_line = 1, end_line = 1, new_lines = { "| Field | Type |" }, old_lines = {} }, nil, {})
assert_eq(tbl_sem.category, "TABLE", "Markdown table row classified as TABLE")

-- Switch back to SPEC.md and test Deleted/Added section detection
vim.api.nvim_set_current_buf(bufnr)
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
  "# Spec",
  "",
  "## 1. Auth",
  "Timeout is 5 seconds.",
  "",
  "## 3. Observability",
  "Emit OpenTelemetry traces.",
})
diff.invalidate_cache(bufnr)
local sec_ch = diff.get_section_changes(bufnr, "HEAD")
assert_eq(#sec_ch.added_sections, 1, "Detected 1 added section (Observability)")
assert_eq(#sec_ch.deleted_sections, 1, "Detected 1 deleted section (Storage)")

-- [Test 12] Approval-Drift Section Snapshot
print("\n[Test 12] Approval-Drift Section Snapshot")
local review = require("super-markdown.spec.review")
local checkpoint = require("super-markdown.spec.checkpoint")
review.review_approve(bufnr, 3) -- Approve ## 1. Auth
local snap_lines = checkpoint.get_section_approved_lines(bufnr, "1. Auth")
assert_true(type(snap_lines) == "table" and #snap_lines >= 2, "Section approval stores body snapshot lines")

-- [Test 13] Live Preview Pane Diff Mirroring
print("\n[Test 13] Live Preview Pane Diff Mirroring")
diff.render(bufnr, { base_ref = "HEAD" })
local pp = require("super-markdown.preview_pane")
pp.open()
local pwin = pp.get_window()
local pbuf = (pwin and vim.api.nvim_win_is_valid(pwin)) and vim.api.nvim_win_get_buf(pwin) or nil
assert_true(pbuf ~= nil and vim.api.nvim_buf_is_valid(pbuf), "Preview pane opened")
local pmarks = vim.api.nvim_buf_get_extmarks(pbuf, ns, 0, -1, { details = true })
assert_true(#pmarks > 0, "Diff extmarks mirrored into Live Preview Pane buffer (" .. #pmarks .. " marks)")
pp.close()

-- [Test 14] Focus ONLY Changes vs HEAD or Another Git Branch
print("\n[Test 14] Focus ONLY Changes vs HEAD or Another Git Branch")
local focus_mod = require("super-markdown.focus")
-- Create a second branch "release-v1" at current HEAD, then edit buffer to diverge from it
vim.fn.system(string.format("git -C %s branch release-v1", vim.fn.shellescape(tmp_dir)))
local branches = diff.list_git_branches(bufnr)
local has_release_branch = false
for _, b in ipairs(branches) do
  if b == "release-v1" then has_release_branch = true end
end
assert_true(has_release_branch, "list_git_branches detects 'release-v1' branch")

local focused_ok = diff.focus_changes(bufnr, "release-v1")
assert_eq(focused_ok, true, "focus_changes(bufnr, 'release-v1') activates cleanly")
assert_eq(diff.get_base_mode(bufnr), "release-v1", "diff base switched to chosen branch 'release-v1'")
assert_eq(diff.is_changed_only(bufnr), true, "changed_only active during focus_changes")
assert_eq(focus_mod.is_enabled(bufnr), true, "focus dimming enabled during focus_changes")
assert_eq(focus_mod.get_scope(bufnr), "changes", "focus scope set to 'changes'")

local exited_ok = diff.focus_changes(bufnr, "off")
assert_eq(exited_ok, false, "focus_changes(bufnr, 'off') exits cleanly")
assert_eq(diff.is_changed_only(bufnr), false, "changed_only disabled after exit")
assert_eq(focus_mod.is_enabled(bufnr), false, "focus dimming disabled after exit")

-- [Test 15] Sticky Header Always Shows Last Header
print("\n[Test 15] Sticky Header Last-Header Preservation & 'last' Mode")
local sticky = require("super-markdown.sticky")
local sbuf = vim.api.nvim_create_buf(false, true)
vim.bo[sbuf].filetype = "markdown"
local slines = {
  "# Root Spec",
  "intro",
  "## Section A",
  "body a1",
  "### Sub A1",
  "body sub1",
  "body sub2",
  "body sub3",
  "body sub4",
  "## Section B",
  "body b1",
  "body b2",
  "body b3",
  "body b4",
  "body b5",
}
vim.api.nvim_buf_set_lines(sbuf, 0, -1, false, slines)
local swin = vim.api.nvim_get_current_win()
vim.api.nvim_win_set_buf(swin, sbuf)
sticky.enable()

-- Case A: topline=6 (past Root Spec L1, Section A L3, Sub A1 L5), while cursor is down in Section B (L12)
vim.api.nvim_win_call(swin, function()
  vim.api.nvim_win_set_cursor(swin, { 6, 0 })
  vim.cmd("normal! zt")
  vim.api.nvim_win_set_cursor(swin, { 12, 0 })
end)
local stacked_a = sticky.get_stacked_headers(swin)
assert_eq(#stacked_a, 3, "Sticky stack keeps all 3 ancestors above topline even when cursor is in lower Section B")
assert_eq(stacked_a[#stacked_a].title, "Sub A1", "Last header in sticky stack is 'Sub A1'")

-- Case B: sticky mode 'last' shows ONLY the last header (not H1)
sticky.set_mode("last")
local stacked_last = sticky.get_stacked_headers(swin)
assert_eq(#stacked_last, 1, "sticky mode 'last' shows single header")
assert_eq(stacked_last[1].title, "Sub A1", "sticky mode 'last' shows the LAST header ('Sub A1'), not H1")

-- Case C: at topline=1 with cursor inside Section B (L12), immediately shows last active header above cursor
vim.api.nvim_win_call(swin, function()
  vim.api.nvim_win_set_cursor(swin, { 1, 0 })
  vim.cmd("normal! zt")
  vim.api.nvim_win_set_cursor(swin, { 12, 0 })
end)
local stacked_cur = sticky.get_stacked_headers(swin)
assert_eq(#stacked_cur, 1, "Shows last active header above cursor when topline=1")
assert_eq(stacked_cur[1].title, "Section B", "Last active header above L12 is 'Section B'")

-- Case D: cursor on line 1 hides sticky header cleanly
vim.api.nvim_win_call(swin, function()
  vim.api.nvim_win_set_cursor(swin, { 1, 0 })
  vim.cmd("normal! zt")
end)
assert_eq(#sticky.get_stacked_headers(swin), 0, "Sticky header hides at line 1")

-- Case E: Sticky float stays strictly within buffer window bounds (no orphan floats, truncation, resize & short-height clamping)
local function count_sticky_floats()
  local cnt = 0
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(w) then
      local b = vim.api.nvim_win_get_buf(w)
      if b and vim.api.nvim_buf_is_valid(b) and vim.bo[b].filetype == "supermarkdown_sticky" then
        cnt = cnt + 1
      end
    end
  end
  return cnt
end

local lbuf = vim.api.nvim_create_buf(false, true)
vim.bo[lbuf].filetype = "markdown"
local long_lines = {
  "# Very Long Root Heading Title That Easily Exceeds Narrow Split Window Widths By Far",
  "intro",
  "## Another Extremely Verbose Subsection Title With Many Extra Words That Would Overflow",
  "sub1",
  "### Deeply Nested Subsection Heading With Even More Characters To Test Width Truncation",
}
for i = 1, 20 do
  table.insert(long_lines, "body line " .. i)
end
vim.api.nvim_buf_set_lines(lbuf, 0, -1, false, long_lines)
vim.api.nvim_win_set_buf(swin, lbuf)
vim.api.nvim_win_call(swin, function()
  vim.api.nvim_win_set_cursor(swin, { 10, 0 })
  vim.cmd("normal! zt")
  vim.api.nvim_win_set_cursor(swin, { 12, 0 })
end)

sticky.set_mode("stack")
sticky.enable()
assert_eq(count_sticky_floats(), 1, "Exactly one sticky float is created (no re-entrant orphan leak)")

-- Open a side split so swin shrinks, and verify float width & truncated lines stay inside swin
vim.cmd("vsplit")
local other_win = vim.api.nvim_get_current_win()
local other_buf = vim.api.nvim_create_buf(false, true)
vim.bo[other_buf].filetype = "lua"
vim.api.nvim_win_set_buf(other_win, other_buf)
vim.api.nvim_win_set_width(swin, 24)
sticky.update_all()

assert_eq(count_sticky_floats(), 1, "No sticky float attached to non-markdown split")
local fwin_narrow = sticky.get_float_win(swin)
assert_eq(fwin_narrow ~= nil and vim.api.nvim_win_is_valid(fwin_narrow), true, "Sticky float active on narrowed markdown split")
assert_eq(vim.api.nvim_win_get_width(fwin_narrow), vim.api.nvim_win_get_width(swin), "Sticky float width matches narrowed window width exactly")
assert_eq(vim.wo[fwin_narrow].wrap, false, "Sticky float disables line wrapping")
local fbuf_narrow = vim.api.nvim_win_get_buf(fwin_narrow)
local max_disp_w = 0
for _, fl in ipairs(vim.api.nvim_buf_get_lines(fbuf_narrow, 0, -1, false)) do
  max_disp_w = math.max(max_disp_w, vim.fn.strdisplaywidth(fl))
end
assert_eq(max_disp_w <= vim.api.nvim_win_get_width(swin), true, "Truncated sticky header text fits strictly within window width")

-- Short height clamping: float height + border never exceeds window height
vim.api.nvim_set_current_win(swin)
vim.cmd("split")
local top_split = vim.api.nvim_get_current_win()
vim.api.nvim_win_set_buf(top_split, other_buf)
vim.api.nvim_win_set_height(swin, 3)
sticky.update_all()
local fwin_short = sticky.get_float_win(swin)
assert_eq(fwin_short ~= nil and vim.api.nvim_win_is_valid(fwin_short), true, "Sticky float adapts to 3-row window")
assert_eq(vim.api.nvim_win_get_height(fwin_short) <= 2, true, "Sticky float height clamped within 3-row window")

vim.api.nvim_win_set_height(swin, 1)
sticky.update_all()
assert_eq(sticky.get_float_win(swin) == nil, true, "Sticky float closes when target window height is 1")

pcall(vim.api.nvim_win_close, top_split, true)
pcall(vim.api.nvim_win_close, other_win, true)
sticky.disable()
assert_eq(count_sticky_floats(), 0, "Disabling sticky headers leaves zero sticky floats")

-- Cleanup temp repo
vim.fn.delete(tmp_dir, "rf")

print(string.format("\n=== Rich Diff Suite: %d Passed, %d Failed ===\n", passed, failed))
if failed > 0 then
  vim.cmd("cquit 1")
end
