-- Automated test suite for REQ-06 through REQ-11 (AI Harness Review Loop)
local config = require("super-markdown.config")
config.setup({})

local checkpoint = require("super-markdown.spec.checkpoint")
local diff_mod = require("super-markdown.spec.diff")
local analyzer = require("super-markdown.spec.analyzer")
local review = require("super-markdown.spec.review")
local harness = require("super-markdown.llm.harness")
local mermaid_preview = require("super-markdown.mermaid.preview")

local passed, failed = 0, 0
local function assert_true(cond, msg)
  if cond then
    passed = passed + 1
  else
    failed = failed + 1
    print("  FAIL: " .. tostring(msg))
  end
end

print("=== Running AI Harness Review Loop Tests (REQ-06..REQ-11) ===")

-- Setup test buffer
local buf = vim.api.nvim_create_buf(false, true)
vim.bo[buf].filetype = "markdown"
vim.api.nvim_win_set_buf(0, buf)

local initial_lines = {
  "# API Spec",
  "",
  "## 1. Authentication",
  "Uses JWT bearer tokens.",
  "",
  "## 2. Architecture",
  "```mermaid",
  "graph TD",
  "  A[Client] --> B[API]",
  "```",
  "",
  "## 3. Billing",
  "- [?] Should invoices support multi-currency?",
  "Flat rate $10/mo.",
}
vim.api.nvim_buf_set_lines(buf, 0, -1, false, initial_lines)

-- [Test 1] REQ-06: Incremental Review Checkpoint & Per-Hunk Accept / Revert
print("\n[Test 1] REQ-06: Review Checkpoints & Per-Hunk Accept/Revert")
checkpoint.clear_memory_cache()
assert_true(diff_mod.set_checkpoint(buf, { silent = true }), "set_checkpoint succeeds")
assert_true(checkpoint.has_checkpoint(buf), "checkpoint exists for buffer")
assert_true(diff_mod.get_base_mode(buf) == "checkpoint", "diff base switched to checkpoint")

-- Simulate AI editing Section 1 and Section 3
local ai_edited = vim.deepcopy(initial_lines)
ai_edited[4] = "Uses JWT bearer tokens with 15m TTL and refresh rotation."
ai_edited[14] = "Tiered rate $20/mo with REQ-42 metering."
vim.api.nvim_buf_set_lines(buf, 0, -1, false, ai_edited)
diff_mod.invalidate_cache(buf)

local hunks, stats = diff_mod.compute_diff(buf, "checkpoint")
assert_true(#hunks == 2, "Expected 2 hunks vs checkpoint, got " .. tostring(#hunks))
assert_true(stats.modified == 2, "Expected 2 modified lines, got " .. tostring(stats.modified))

-- Accept ONLY the first hunk (L4); second hunk (L14) must remain!
assert_true(diff_mod.accept_hunk_at_cursor(buf, 4), "accept_hunk_at_cursor succeeds on L4")
local hunks_after_accept = diff_mod.compute_diff(buf, "checkpoint")
assert_true(#hunks_after_accept == 1, "Expected 1 remaining hunk after accepting first, got " .. tostring(#hunks_after_accept))
assert_true(hunks_after_accept[1].start_line == 14, "Remaining hunk should be at L14")

-- Revert the remaining hunk at L14 back to checkpoint
assert_true(diff_mod.revert_hunk_at_cursor(buf, 14), "revert_hunk_at_cursor succeeds on L14")
local reverted_line = vim.api.nvim_buf_get_lines(buf, 13, 14, false)[1]
assert_true(reverted_line == "Flat rate $10/mo.", "L14 reverted back to checkpoint line, got: " .. tostring(reverted_line))
local hunks_after_revert = diff_mod.compute_diff(buf, "checkpoint")
assert_true(#hunks_after_revert == 0, "Expected 0 hunks after reverting remaining hunk")

-- [Test 2] REQ-08: Section Approval Drift Detection (STALE APPROVAL)
print("\n[Test 2] REQ-08: Approval Drift Detection")
review.review_approve(buf, 3) -- Approve "## 1. Authentication"
analyzer.clear_cache(buf)
local an1 = analyzer.analyze(buf)
local auth_sec1 = nil
for _, s in ipairs(an1.sections) do
  if s.title:find("Authentication", 1, true) then auth_sec1 = s end
end
assert_true(auth_sec1 ~= nil and auth_sec1.review_status == "APPROVED", "Section 1 marked APPROVED")
assert_true(not auth_sec1.approval_stale, "Freshly approved section is NOT stale")

-- Now simulate AI silently modifying Section 1 after human approved it
local cur = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
for i, l in ipairs(cur) do
  if l:find("Uses JWT", 1, true) then
    cur[i] = "Uses basic auth without expiry (AI stealth edit)."
    break
  end
end
vim.api.nvim_buf_set_lines(buf, 0, -1, false, cur)
analyzer.clear_cache(buf)
local an2 = analyzer.analyze(buf)
local auth_sec2 = nil
for _, s in ipairs(an2.sections) do
  if s.title:find("Authentication", 1, true) then auth_sec2 = s end
end
assert_true(auth_sec2 ~= nil and auth_sec2.approval_stale == true, "Silently edited APPROVED section flagged as approval_stale")

-- [Test 3] REQ-07: Changed-Only View Toggle
print("\n[Test 3] REQ-07: Changed-Only View")
local active_co = diff_mod.toggle_changed_only(buf)
assert_true(active_co == true and diff_mod.is_changed_only(buf), "Changed-Only View activated when changes/stale sections exist")
local off_co = diff_mod.toggle_changed_only(buf)
assert_true(off_co == false and not diff_mod.is_changed_only(buf), "Changed-Only View toggles off cleanly")

-- [Test 4] REQ-09: Direct AI Harness Dispatch & Pending Directives
print("\n[Test 4] REQ-09: Direct AI Harness Dispatch")
local dispatched_payloads = {}
config.options.harness.transport = "callback"
config.options.harness.callback = function(payload)
  table.insert(dispatched_payloads, payload)
end

local ok_ask, tr_ask = harness.ask_change(buf, 3, 6, "Enforce OAuth2 PKCE instead of basic auth")
assert_true(ok_ask and tr_ask == "callback", "ask_change dispatched via callback transport")
assert_true(#dispatched_payloads == 1, "Callback received 1 payload")
assert_true(dispatched_payloads[1].prompt:find("Enforce OAuth2 PKCE", 1, true) ~= nil, "Prompt includes human directive")
assert_true(dispatched_payloads[1].start_line == 3 and dispatched_payloads[1].end_line == 6, "Payload includes exact line range")

local ok_dir, tr_dir, dir_count = harness.send_pending_directives(buf)
assert_true(ok_dir and tr_dir == "callback" and dir_count >= 1, "send_pending_directives dispatched pending [?] directive")
assert_true(dispatched_payloads[2].prompt:find("multi-currency", 1, true) ~= nil, "Directive prompt includes [?] question")

-- [Test 5] REQ-10: Visual Mermaid Before/After Diff Extraction
print("\n[Test 5] REQ-10: Visual Mermaid Before/After Diff")
local cur_lines_mmd = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
for i, l in ipairs(cur_lines_mmd) do
  if l:find("A[Client] --> B[API]", 1, true) then
    cur_lines_mmd[i] = "  A[Client] --> G[Gateway] --> B[API]"
    break
  end
end
vim.api.nvim_buf_set_lines(buf, 0, -1, false, cur_lines_mmd)
local new_mmd_code = "graph TD\n  A[Client] --> G[Gateway] --> B[API]"
local base_mmd, base_lbl = mermaid_preview.extract_base_mermaid_block(buf, 1, new_mmd_code)
assert_true(base_mmd ~= nil and base_mmd:find("A[Client] --> B[API]", 1, true) ~= nil, "Extracted original Mermaid block from checkpoint")
assert_true(base_lbl == "checkpoint", "Base label reported as checkpoint")

-- [Test 6] REQ-11: Live AI-Change Digest on Disk Reload
print("\n[Test 6] REQ-11: Live AI-Change Digest")
local digest = diff_mod.summarize_reload_delta(buf, initial_lines, cur_lines_mmd, { silent = true })
assert_true(digest.changed == true, "Digest detects reload changes")
assert_true(digest.sections >= 2, "Digest counts >= 2 changed sections, got " .. tostring(digest.sections))
assert_true(digest.diagrams >= 1, "Digest detects modified Mermaid diagram, got " .. tostring(digest.diagrams))
assert_true(digest.message and digest.message:find("diagram", 1, true) ~= nil, "Digest message mentions diagram change")

print(string.format("\nResults: %d passed, %d failed", passed, failed))
if failed > 0 then
  vim.cmd("cq 1")
end
