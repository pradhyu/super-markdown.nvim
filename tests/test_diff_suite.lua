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
  "SuperMarkdownDiffBadgeMove",
  "SuperMarkdownDiffSplitAddLine",
  "SuperMarkdownDiffSplitDelLine",
  "SuperMarkdownDiffSplitChangeLine",
  "SuperMarkdownDiffSplitChangeOldWord",
  "SuperMarkdownDiffSplitChangeNewWord",
  "SuperMarkdownDiffSplitMoveLine",
  "SuperMarkdownDiffSplitFiller",
  "SuperMarkdownDiffSignMove",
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

-- [Test 17] Side-by-Side Diff (<leader>mds) Live Edit, Jump ]c/[c from Left Pane, Winbar & Diff Folds
print("\n[Test 17] Side-by-Side Diff Live Edit, Navigation, Winbar & Folds")
local mds_path = tmp_dir .. "/mds_live.md"
local mds_orig = {
  "# Title",
  "Line 2",
  "Line 3",
  "Line 4",
  "Line 5",
  "Line 6",
}
vim.fn.writefile(mds_orig, mds_path)
vim.fn.system(string.format("git -C %s add mds_live.md && git -C %s commit -q -m 'add mds_live'", vim.fn.shellescape(tmp_dir), vim.fn.shellescape(tmp_dir)))

local mds_mod = {
  "Inserted at BOF",
  "# Title",
  "Line 2",
  "Line 3 changed",
  "Line 4",
  "Line 5",
}
vim.fn.writefile(mds_mod, mds_path)
vim.cmd("edit " .. vim.fn.fnameescape(mds_path))
local mds_buf = vim.api.nvim_get_current_buf()

local mds_sess = diff.open_diff_split(mds_buf)
assert_true(mds_sess ~= nil, "open_diff_split created session on multi-hunk file")
assert_true(vim.wo[mds_sess.base_win].winbar:find("%<", 1, true) ~= nil, "Left winbar protects BASE label from left-truncation with %<")
assert_true(vim.wo[mds_sess.source_win].winbar:find("%<", 1, true) ~= nil, "Right winbar protects WORKING label from left-truncation with %<")

-- Edit right pane and fire TextChanged + BufWritePost:
-- Pure add stays green, in-place wording edit uses SplitChangeLine + word pill (not full insert/delete), and 0 ghost lines
vim.api.nvim_buf_set_lines(mds_buf, 3, 4, false, { "Line 3 edited live" })
vim.api.nvim_exec_autocmds("TextChanged", { buffer = mds_buf })
vim.cmd("silent write")
local ns_d = vim.api.nvim_create_namespace("super_markdown_spec_diff")
local r_marks = vim.api.nvim_buf_get_extmarks(mds_buf, ns_d, 0, -1, { details = true })
local l_marks = vim.api.nvim_buf_get_extmarks(mds_sess.base_buf, ns_d, 0, -1, { details = true })
local split_change_cnt, split_word_cnt, ghost_cnt, green_cnt, left_change_cnt, left_del_cnt = 0, 0, 0, 0, 0, 0
for _, m in ipairs(r_marks) do
  local d = m[4]
  if d.line_hl_group == "SuperMarkdownDiffSplitChangeLine" then split_change_cnt = split_change_cnt + 1 end
  if d.hl_group == "SuperMarkdownDiffSplitChangeNewWord" then split_word_cnt = split_word_cnt + 1 end
  if d.line_hl_group == "SuperMarkdownDiffSplitAddLine" or d.line_hl_group == "SuperMarkdownDiffAddLine" then green_cnt = green_cnt + 1 end
  if d.virt_lines and #d.virt_lines > 0 then ghost_cnt = ghost_cnt + #d.virt_lines end
end
for _, m in ipairs(l_marks) do
  local d = m[4]
  if d.line_hl_group == "SuperMarkdownDiffSplitChangeLine" then left_change_cnt = left_change_cnt + 1 end
  if d.line_hl_group == "SuperMarkdownDiffSplitDelLine" then left_del_cnt = left_del_cnt + 1 end
end
assert_eq(green_cnt, 1, "Live edit/save highlights pure BOF insertion as SplitAddLine (1 green line)")
assert_eq(split_change_cnt, 1, "Live edit/save highlights in-place edit ('Line 3' -> 'Line 3 edited live') as SplitChangeLine")
assert_true(split_word_cnt >= 1, "Live edit/save highlights exact added words on modified line with SplitChangeNewWord")
assert_eq(left_change_cnt, 1, "Left base pane marks modified 'Line 3' as SplitChangeLine (not delete)")
assert_eq(left_del_cnt, 1, "Left base pane marks pure deleted 'Line 6' as SplitDelLine")
assert_eq(ghost_cnt, 0, "Live edit/save inside diff split injects 0 ghost virtual lines")

-- Jump ]c / [c from LEFT pane syncs cursor across panes
vim.api.nvim_set_current_win(mds_sess.base_win)
vim.api.nvim_win_set_cursor(mds_sess.base_win, { 1, 0 })
diff.jump_next()
assert_true(vim.api.nvim_win_get_cursor(mds_sess.base_win)[1] > 1, "jump_next (]c) works from left base pane")
local after_next_r = vim.api.nvim_win_get_cursor(mds_sess.source_win)[1]
diff.jump_prev()
assert_true(vim.api.nvim_win_get_cursor(mds_sess.source_win)[1] ~= after_next_r, "jump_prev ([c) works from left base pane")

-- Diff folds (zR / zM) inside diff split preserve foldmethod='diff' on both panes
local folds = require("super-markdown.folds")
folds.expand_all()
assert_eq(vim.wo[mds_sess.base_win].foldmethod, "diff", "expand_all (zR) inside diff split preserves foldmethod='diff' on left pane")
assert_eq(vim.wo[mds_sess.source_win].foldmethod, "diff", "expand_all (zR) inside diff split preserves foldmethod='diff' on right pane")
folds.collapse_all()
assert_eq(vim.wo[mds_sess.base_win].foldmethod, "diff", "collapse_all (zM) inside diff split preserves foldmethod='diff' on left pane")

-- Calling <leader>mdb (toggle_base_mode) while focused in LEFT base pane updates source_buf & reloads left pane
vim.api.nvim_set_current_win(mds_sess.base_win)
local base_before = diff.get_base_mode(mds_buf)
diff.toggle_base_mode()
assert_true(diff.get_base_mode(mds_buf) ~= base_before, "toggle_base_mode from left base pane switches source_buf base ref")
diff.toggle_base_mode()
assert_eq(diff.get_base_mode(mds_buf), base_before, "toggle_base_mode from left base pane cycles back cleanly")

diff.close_diff_split(mds_sess.tab)

-- [Test 18] Multi-Hunk Staging & Unstaging (BOF Add + Middle Change + EOF Delete) Without Index Corruption
print("\n[Test 18] Multi-Hunk Staging & Unstaging (BOF/Middle/EOF)")
vim.fn.writefile(mds_mod, mds_path)
vim.cmd("edit!")
diff.invalidate_cache(mds_buf)
local mh = diff.compute_diff(mds_buf, "index")
assert_eq(#mh, 3, "3 hunks detected (BOF add, middle change, EOF delete)")

-- Stage all 3 hunks in reverse order (EOF delete -> middle change -> BOF add)
for i = #mh, 1, -1 do
  assert_eq(diff.accept_hunk_at_cursor(mds_buf, mh[i].start_line, { no_advance = true, silent = true }), true, "Staged hunk #" .. i)
end
assert_eq(#diff.compute_diff(mds_buf, "index"), 0, "0 unstaged hunks after staging all 3")
assert_eq(diff.get_staged_summary(mds_buf).hunk_count, 3, "3 staged hunks vs HEAD")

-- Unstage all 3 hunks in reverse order (must cleanly restore 0 staged hunks with zero line-offset drift!)
for step = 1, 3 do
  local st = diff.get_staged_summary(mds_buf)
  local target = st.hunks[#st.hunks]
  assert_eq(diff.unstage_hunk_at_cursor(mds_buf, target.start_line, { silent = true }), true, "Unstaged reverse step " .. step)
end
assert_eq(diff.get_staged_summary(mds_buf).hunk_count, 0, "0 staged hunks remain after unstaging all 3 (no git index corruption)")
local cached_empty = vim.trim(vim.fn.system(string.format("git -C %s diff --cached -- mds_live.md", vim.fn.shellescape(tmp_dir))))
assert_eq(cached_empty, "", "git diff --cached is completely empty after unstaging all hunks")

-- [Test 19] toggle_base_mode Cycles Cleanly Without Fabricating Empty Checkpoint
print("\n[Test 19] toggle_base_mode Cycle Integrity")
diff.invalidate_cache(mds_buf)
diff.render(mds_buf, { base_ref = "index" })
assert_eq(diff.get_base_mode(mds_buf), "index", "Starts on git index base")
diff.toggle_base_mode(mds_buf)
assert_eq(diff.get_base_mode(mds_buf), "HEAD", "Cycles index -> HEAD")
diff.toggle_base_mode(mds_buf)
assert_eq(diff.get_base_mode(mds_buf), "index", "Cycles HEAD -> index cleanly when no checkpoint exists")
assert_eq(#diff.compute_diff(mds_buf), 3, "All 3 hunks remain visible after cycling base")

-- [Test 20] Opening <leader>mds From Live Preview Pane Resolves Source Markdown Buffer
print("\n[Test 20] Side-by-Side Diff From Preview Pane")
local pp = require("super-markdown.preview_pane")
pp.open({ bufnr = mds_buf })
vim.api.nvim_set_current_win(pp.get_window())
local pp_sess = diff.open_diff_split()
assert_true(pp_sess ~= nil, "open_diff_split succeeds when invoked from Live Preview Pane")
assert_eq(pp_sess and pp_sess.source_buf, mds_buf, "Resolved underlying markdown buffer from preview pane")
if pp_sess then diff.close_diff_split(pp_sess.tab) end
pp.close()

-- [Test 21] Stale Legacy <leader>md Prefix Collision Auto-Cleared on Buffer Keymap Setup
print("\n[Test 21] Stale Legacy Prefix Keymap Collision Resolution")
vim.g.mapleader = " "
vim.keymap.set("n", "<leader>md", "<cmd>SuperMarkdown diff<cr>", { buffer = mds_buf })
sm.setup_buffer_keymaps(mds_buf)
local stale_md = vim.api.nvim_buf_call(mds_buf, function()
  return vim.fn.maparg(" md", "n", false, true)
end)
assert_eq(stale_md.rhs, nil, "Stale legacy '<leader>md' SuperMarkdown prefix mapping cleared so '<leader>mds' never collides")
local active_mds = vim.api.nvim_buf_call(mds_buf, function()
  return vim.fn.maparg(" mds", "n", false, true)
end)
assert_true(active_mds.callback ~= nil, "'<leader>mds' side-by-side diff mapping active")

-- [Test 22] Fresh <leader>mdi (toggle_inline_deleted) Shows Unstaged Ghost Lines on First Press
print("\n[Test 22] Fresh <leader>mdi Shows Unstaged Diff Ghost Lines on First Press")
diff.clear(mds_buf)
assert_eq(diff.is_enabled(mds_buf), false, "Diff starts disabled before fresh <leader>mdi")
local first_mdi = diff.toggle_inline_deleted(mds_buf)
assert_eq(first_mdi, true, "First press of <leader>mdi when diff is off enables and SHOWS inline ghost lines")
assert_eq(diff.get_base_mode(mds_buf), "index", "Fresh <leader>mdi diffs against git index (unstaged changes)")
local mdi_marks = vim.api.nvim_buf_get_extmarks(mds_buf, ns_d, 0, -1, { details = true })
local mdi_ghosts = 0
for _, m in ipairs(mdi_marks) do
  if m[4].virt_lines and #m[4].virt_lines > 0 then
    mdi_ghosts = mdi_ghosts + #m[4].virt_lines
  end
end
assert_true(mdi_ghosts >= 2, "First press of <leader>mdi renders previous/deleted unstaged ghost lines")
local second_mdi = diff.toggle_inline_deleted(mds_buf)
assert_eq(second_mdi, false, "Second press of <leader>mdi toggles inline ghost lines OFF")

-- [Test 23] Intelligent Sub-Hunk Classification: Wording Edit vs Unrelated Replace vs Mixed Hunk
print("\n[Test 23] Intelligent Sub-Hunk Classification & Smart Word Diff")
-- 23a: Single-line wording tweak -> paired as 'change'
local tweak_pair = diff.pair_word_diffs(
  { "The timeout must be 30 seconds before retrying." },
  { "The timeout must be 5 seconds before retrying." }
)
assert_eq(tweak_pair.old_kind[1], "change", "Wording tweak old line classified as 'change'")
assert_eq(tweak_pair.new_kind[1], "change", "Wording tweak new line classified as 'change'")
assert_eq(tweak_pair.modified_count, 1, "Wording tweak counts 1 modified line")

-- 23b: Completely unrelated 1-to-1 replacement -> NOT paired ('delete' + 'add')
local repl_pair = diff.pair_word_diffs(
  { "Remove this legacy note completely." },
  { "Added Redis cache layer for speed." }
)
assert_eq(repl_pair.old_kind[1], "delete", "Unrelated 1-to-1 old line classified as pure 'delete'")
assert_eq(repl_pair.new_kind[1], "add", "Unrelated 1-to-1 new line classified as pure 'add'")
assert_eq(repl_pair.modified_count, 0, "Unrelated replacement counts 0 modified lines")

-- 23c: Mixed multi-line hunk with pure add + modified + pure delete + modified
local mixed_pair = diff.pair_word_diffs(
  { "- Auth uses JWT tokens.", "- Remove old cookie parser.", "- Timeout is 30s." },
  { "- Added OAuth2 support.", "- Auth uses signed JWT tokens.", "- Timeout is 5s." }
)
assert_eq(mixed_pair.new_kind[1], "add", "Inserted bullet in mixed hunk classified as 'add'")
assert_eq(mixed_pair.old_kind[1], "change", "Reworded Auth bullet (old) classified as 'change'")
assert_eq(mixed_pair.new_kind[2], "change", "Reworded Auth bullet (new) classified as 'change'")
assert_eq(mixed_pair.old_kind[2], "delete", "Removed cookie parser bullet classified as 'delete'")
assert_eq(mixed_pair.old_kind[3], "change", "Reworded Timeout bullet (old) classified as 'change'")
assert_eq(mixed_pair.new_kind[3], "change", "Reworded Timeout bullet (new) classified as 'change'")
assert_eq(mixed_pair.modified_count, 2, "Mixed hunk reports 2 modified lines")
assert_eq(mixed_pair.added_count, 1, "Mixed hunk reports 1 pure added line")
assert_eq(mixed_pair.deleted_count, 1, "Mixed hunk reports 1 pure deleted line")

-- 23d: Typo fix in single-word heading caught by hybrid character-bigram similarity
local typo_pair = diff.pair_word_diffs({ "# Configuraton" }, { "# Configuration" })
assert_eq(typo_pair.old_kind[1], "change", "1-word typo heading '# Configuraton' -> '# Configuration' recognized as 'change'")
assert_eq(typo_pair.new_kind[1], "change", "1-word typo heading new side recognized as 'change'")

-- 23e: Phrase coalescing & snake_case precision in compute_word_diff
local phrase_wd = diff.compute_word_diff("The quick brown fox jumps", "The slow red fox jumps")
assert_eq(#phrase_wd.old_spans, 1, "Adjacent changed words coalesce into 1 clean old phrase span")
assert_eq(("The quick brown fox jumps"):sub(phrase_wd.old_spans[1][1] + 1, phrase_wd.old_spans[1][2]), "quick brown", "Old coalesced span is 'quick brown'")
assert_eq(("The slow red fox jumps"):sub(phrase_wd.new_spans[1][1] + 1, phrase_wd.new_spans[1][2]), "slow red", "New coalesced span is 'slow red'")

local snake_wd = diff.compute_word_diff("Set auth_timeout_ms to 500", "Set auth_timeout_sec to 500")
assert_eq(("Set auth_timeout_ms to 500"):sub(snake_wd.old_spans[1][1] + 1, snake_wd.old_spans[1][2]), "ms", "snake_case diff highlights only changed segment 'ms'")
assert_eq(("Set auth_timeout_sec to 500"):sub(snake_wd.new_spans[1][1] + 1, snake_wd.new_spans[1][2]), "sec", "snake_case diff highlights only changed segment 'sec'")

-- [Test 24] Prose Paragraph Reflow Cross-Line Word Diff
print("\n[Test 24] Prose Paragraph Reflow Word Diff")
local reflow_old = {
  "The authentication gateway validates every incoming request using JWT tokens",
  "before forwarding the payload to the downstream microservice cluster.",
}
local reflow_new = {
  "The authentication gateway validates every incoming HTTP request",
  "using signed JWT tokens before forwarding the payload to the",
  "downstream microservice cluster.",
}
local reflow_res = diff.pair_word_diffs(reflow_old, reflow_new)
assert_eq(reflow_res.reflow, true, "Reflowed 2->3 line prose paragraph detected as reflow")
assert_eq(reflow_res.new_kind[1], "reflow", "Reflowed line 1 classified as 'reflow'")
assert_eq(reflow_res.new_kind[3], "reflow", "Reflowed line 3 classified as 'reflow'")
assert_eq(#reflow_res.new_wd[1].new_spans, 1, "Only 1 word span ('HTTP') highlighted on reflowed line 1")
assert_eq(reflow_new[1]:sub(reflow_res.new_wd[1].new_spans[1][1] + 1, reflow_res.new_wd[1].new_spans[1][2]), "HTTP", "Exact reflowed addition on L1 is 'HTTP'")
assert_eq(#reflow_res.new_wd[2].new_spans, 1, "Only 1 word span ('signed') highlighted on reflowed line 2")
assert_eq(reflow_new[2]:sub(reflow_res.new_wd[2].new_spans[1][1] + 1, reflow_res.new_wd[2].new_spans[1][2]), "signed", "Exact reflowed addition on L2 is 'signed'")
assert_eq(#reflow_res.new_wd[3].new_spans, 0, "Unchanged wrapped tail on L3 has 0 highlighted spans")

-- [Test 25] Cross-Hunk Moved-Line Detection & Smart Split diffopt Save/Restore
print("\n[Test 25] Moved-Line Detection & Split diffopt Save/Restore")
local move_path = tmp_dir .. "/moved_spec.md"
local move_orig = {
  "# Spec",
  "",
  "## Section A",
  "- Validate all incoming JWT signatures strictly against JWKS.",
  "- Timeout is 30 seconds for upstream requests.",
  "",
  "## Section B",
  "- Emit OpenTelemetry spans for every RPC.",
}
local move_new = {
  "# Spec",
  "",
  "## Section A",
  "- Timeout is 5 seconds for upstream requests.",
  "",
  "## Section B",
  "- Emit OpenTelemetry spans for every RPC.",
  "- Validate all incoming JWT signatures strictly against JWKS.",
}
vim.fn.writefile(move_orig, move_path)
vim.fn.system(string.format("git -C %s add moved_spec.md && git -C %s commit -q -m 'add moved_spec'", vim.fn.shellescape(tmp_dir), vim.fn.shellescape(tmp_dir)))
vim.fn.writefile(move_new, move_path)
vim.cmd("edit " .. vim.fn.fnameescape(move_path))
local move_buf = vim.api.nvim_get_current_buf()

local diffopt_before = vim.o.diffopt
local mv_sess = diff.open_diff_split(move_buf, "HEAD")
assert_true(mv_sess ~= nil, "Opened side-by-side diff on moved+edited spec")
assert_true(vim.o.diffopt:find("algorithm:histogram", 1, true) ~= nil, "Side-by-side diff enables algorithm:histogram in diffopt")
assert_true(vim.wo[mv_sess.source_win].winhighlight:find("DiffDelete:SuperMarkdownDiffSplitFiller", 1, true) ~= nil, "Right pane maps DiffDelete filler to neutral SplitFiller (not red)")
assert_true(vim.wo[mv_sess.base_win].winhighlight:find("DiffChange:SuperMarkdownDiffSplitChangeLine", 1, true) ~= nil, "Left pane maps DiffChange to calm SplitChangeLine")
assert_true(vim.wo[mv_sess.source_win].winhighlight:find("DiffChange:SuperMarkdownDiffSplitChangeLine", 1, true) ~= nil, "Right pane maps DiffChange to calm SplitChangeLine")

local mv_left_marks = vim.api.nvim_buf_get_extmarks(mv_sess.base_buf, ns_d, 0, -1, { details = true })
local mv_right_marks = vim.api.nvim_buf_get_extmarks(move_buf, ns_d, 0, -1, { details = true })
local l_moved, l_change, l_old_word = 0, 0, 0
for _, m in ipairs(mv_left_marks) do
  local d = m[4]
  if d.line_hl_group == "SuperMarkdownDiffSplitMoveLine" then l_moved = l_moved + 1 end
  if d.line_hl_group == "SuperMarkdownDiffSplitChangeLine" then l_change = l_change + 1 end
  if d.hl_group == "SuperMarkdownDiffSplitChangeOldWord" then l_old_word = l_old_word + 1 end
end
local r_moved, r_change, r_new_word = 0, 0, 0
for _, m in ipairs(mv_right_marks) do
  local d = m[4]
  if d.line_hl_group == "SuperMarkdownDiffSplitMoveLine" then r_moved = r_moved + 1 end
  if d.line_hl_group == "SuperMarkdownDiffSplitChangeLine" then r_change = r_change + 1 end
  if d.hl_group == "SuperMarkdownDiffSplitChangeNewWord" then r_new_word = r_new_word + 1 end
end
assert_eq(l_moved, 1, "Left pane marks relocated bullet as SplitMoveLine (not delete)")
assert_eq(r_moved, 1, "Right pane marks relocated bullet as SplitMoveLine (not add)")
assert_eq(l_change, 1, "Left pane marks '30 -> 5' line as SplitChangeLine")
assert_eq(r_change, 1, "Right pane marks '30 -> 5' line as SplitChangeLine")
assert_eq(l_old_word, 1, "Left pane highlights exact old word ('30') with SplitChangeOldWord")
assert_eq(r_new_word, 1, "Right pane highlights exact new word ('5') with SplitChangeNewWord")

diff.close_diff_split(mv_sess.tab)
assert_eq(vim.o.diffopt, diffopt_before, "Closing side-by-side diff restores user's original diffopt cleanly")

-- [Test 26] Wrapped-Line Horizontal Alignment Balancing & Clean Namespace Teardown
print("\n[Test 26] Side-by-Side Wrapped-Line Alignment & Clean Teardown")
local wrap_path = tmp_dir .. "/wrap_align.md"
local wrap_orig = {
  "## 1. Wrap Alignment",
  "All legacy fallback handlers are invoked automatically whenever the primary upstream gateway fails completely.",
  "## 2. Next Section",
  "Unchanged trailing line.",
}
local wrap_new = {
  "## 1. Wrap Alignment",
  "Short edited line.",
  "## 2. Next Section",
  "Unchanged trailing line.",
}
vim.fn.writefile(wrap_orig, wrap_path)
vim.fn.system(string.format("git -C %s add wrap_align.md && git -C %s commit -q -m 'add wrap_align'", vim.fn.shellescape(tmp_dir), vim.fn.shellescape(tmp_dir)))
vim.fn.writefile(wrap_new, wrap_path)
vim.cmd("edit " .. vim.fn.fnameescape(wrap_path))
local wrap_buf = vim.api.nvim_get_current_buf()

local w_sess = diff.open_diff_split(wrap_buf, "HEAD")
assert_true(w_sess ~= nil, "Opened side-by-side diff for wrap-alignment check")
assert_eq(vim.wo[w_sess.base_win].linebreak, true, "Left pane enables word-boundary linebreak")
assert_eq(vim.wo[w_sess.source_win].linebreak, true, "Right pane enables word-boundary linebreak")
assert_eq(vim.wo[w_sess.base_win].signcolumn, "yes", "Left pane pins signcolumn='yes' for symmetric gutter width")
assert_eq(vim.wo[w_sess.source_win].signcolumn, "yes", "Right pane pins signcolumn='yes' for symmetric gutter width")
vim.cmd("redraw!")
local ns_align = vim.api.nvim_create_namespace("super_markdown_split_align")
local right_align_marks = vim.api.nvim_buf_get_extmarks(wrap_buf, ns_align, 0, -1, { details = true })
assert_true(#right_align_marks >= 1, "Shorter right-pane wrapped line receives alignment padding so Section 2 stays horizontally synced")

diff.close_diff_split(w_sess.tab)
local align_after_close = vim.api.nvim_buf_get_extmarks(wrap_buf, ns_align, 0, -1, {})
assert_eq(#align_after_close, 0, "Closing side-by-side diff clears all NS_SPLIT_ALIGN padding extmarks from source buffer")

-- Cleanup temp repo
vim.fn.delete(tmp_dir, "rf")

print(string.format("\n=== Rich Diff Suite: %d Passed, %d Failed ===\n", passed, failed))
if failed > 0 then
  vim.cmd("cquit 1")
end
