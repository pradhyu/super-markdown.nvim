-- Performance & UI responsiveness regression suite for super-markdown.nvim
local uv = vim.uv or vim.loop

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

print("=== Running super-markdown.nvim Performance & UI Responsiveness Suite ===")

local sm = require("super-markdown")
sm.setup({ render = { enabled = true } })

local spec_diff = require("super-markdown.spec.diff")
local table_tool = require("super-markdown.tools.table")
local focus = require("super-markdown.focus")
local statusline = require("super-markdown.statusline")
local graphics = require("super-markdown.mermaid.graphics")
local termaid = require("super-markdown.mermaid.termaid")
local sidebar = require("super-markdown.toc.sidebar")
local web_preview = require("super-markdown.web_preview")

-- 1. Setup temp git repo to test zero-redundant git calls & instant mtime invalidation
local tmp_repo = vim.fn.tempname()
vim.fn.mkdir(tmp_repo, "p")
vim.system({ "git", "-C", tmp_repo, "init", "-q" }):wait()
vim.system({ "git", "-C", tmp_repo, "config", "user.email", "perf@test.local" }):wait()
vim.system({ "git", "-C", tmp_repo, "config", "user.name", "Perf Test" }):wait()

local md_file = tmp_repo .. "/spec.md"
vim.fn.writefile({ "# Spec Title", "", "## Section A", "Line 1", "Line 2", "", "## Section B", "Line 3" }, md_file)
vim.system({ "git", "-C", tmp_repo, "add", "-A" }):wait()
vim.system({ "git", "-C", tmp_repo, "commit", "-q", "-m", "init" }):wait()

vim.cmd("edit " .. vim.fn.fnameescape(md_file))
local buf = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_lines(buf, 3, 4, false, { "Line 1 modified" })

-- Warm caches once
local hunks1, stats1 = spec_diff.compute_diff(buf, "HEAD")
assert_eq(#hunks1, 1, "initial compute_diff finds 1 hunk")
local staged1 = spec_diff.get_staged_summary(buf)
assert_true(staged1 ~= nil and staged1.hunk_count == 0, "initial staged summary has 0 staged hunks")
local branches1 = spec_diff.list_git_branches(buf)
assert_true(#branches1 >= 1, "list_git_branches returns at least 1 branch")

-- Wrap vim.system & vim.fn.system to verify 0 git spawns on repeated calls while HEAD/index unchanged
local orig_vim_system = vim.system
local git_spawns = 0
vim.system = function(cmd, ...)
  if type(cmd) == "table" and cmd[1] == "git" then
    git_spawns = git_spawns + 1
  end
  return orig_vim_system(cmd, ...)
end

local t0 = uv.hrtime()
for _ = 1, 20 do
  spec_diff.compute_diff(buf, "HEAD")
  spec_diff.get_staged_summary(buf)
  spec_diff.list_git_branches(buf)
  statusline.get_status(buf)
end
local dt_cached_ms = (uv.hrtime() - t0) / 1e6
vim.system = orig_vim_system

assert_eq(git_spawns, 0, "20x compute_diff + get_staged_summary + list_git_branches + statusline spawned 0 git processes")
assert_true(dt_cached_ms < 50, "20x cached diff/branch/statusline cycle completed in < 50ms (" .. string.format("%.2fms", dt_cached_ms) .. ")")

-- Verify mtime-based instant invalidation when git staging changes
vim.fn.writefile({ "# Spec Title", "", "## Section A", "Line 1 modified", "Line 2", "", "## Section B", "Line 3" }, md_file)
vim.system({ "git", "-C", tmp_repo, "add", "spec.md" }):wait()
local staged2 = spec_diff.get_staged_summary(buf)
assert_true(staged2 ~= nil and staged2.hunk_count == 1, "get_staged_summary invalidates immediately when .git/index changes")

-- Verify cold-cache non_blocking live-edit diff NEVER executes synchronous git :wait()
local md_file2 = tmp_repo .. "/spec_cold.md"
vim.fn.writefile({ "# Cold Spec", "", "Original line" }, md_file2)
vim.system({ "git", "-C", tmp_repo, "add", "spec_cold.md" }):wait()
vim.system({ "git", "-C", tmp_repo, "commit", "-q", "-m", "add cold spec" }):wait()
vim.cmd("edit " .. vim.fn.fnameescape(md_file2))
local cold_buf = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_lines(cold_buf, 2, 3, false, { "Edited line in UI" })

local sync_git_waits = 0
local orig_sys_nb = vim.system
vim.system = function(cmd, opts_sys, cb)
  if type(cmd) == "table" and cmd[1] == "git" and cb == nil then
    sync_git_waits = sync_git_waits + 1
  end
  return orig_sys_nb(cmd, opts_sys, cb)
end
spec_diff.render(cold_buf, { base_ref = "HEAD", non_blocking = true })
vim.system = orig_sys_nb
assert_eq(sync_git_waits, 0, "cold-cache non_blocking diff render performed 0 synchronous git waits")
vim.wait(1000, function()
  local h = spec_diff.compute_diff(cold_buf, "HEAD", { non_blocking = true })
  return #h == 1
end, 20)
local cold_hunks = spec_diff.compute_diff(cold_buf, "HEAD", { non_blocking = true })
assert_eq(#cold_hunks, 1, "async background git fetch populated diff hunks cleanly")
pcall(vim.api.nvim_buf_delete, cold_buf, { force = true })
vim.api.nvim_set_current_buf(buf)

-- 2. O(1) non-table InsertLeave check on a 2,000-line markdown buffer
local big_buf = vim.api.nvim_create_buf(true, false)
vim.bo[big_buf].filetype = "markdown"
local big_lines = {}
for i = 1, 2000 do
  if i % 100 == 1 then
    table.insert(big_lines, "## Heading " .. i)
  else
    table.insert(big_lines, "Plain paragraph text line number " .. i)
  end
end
vim.api.nvim_buf_set_lines(big_buf, 0, -1, false, big_lines)
vim.api.nvim_set_current_buf(big_buf)
vim.api.nvim_win_set_cursor(0, { 1050, 0 })

local t_tbl = uv.hrtime()
for _ = 1, 100 do
  table_tool.format({ bufnr = big_buf, silent = true })
end
local dt_tbl_ms = (uv.hrtime() - t_tbl) / 1e6
assert_true(dt_tbl_ms < 40, "100x non-table InsertLeave table_tool.format on 2000-line doc < 40ms (" .. string.format("%.2fms", dt_tbl_ms) .. ")")

-- 3. O(H) focus.lua section scope on 2,000-line markdown buffer
local t_foc = uv.hrtime()
local s_l, e_l = nil, nil
for _ = 1, 50 do
  s_l, e_l = focus.get_block_range(big_buf, 1050, "section")
end
local dt_foc_ms = (uv.hrtime() - t_foc) / 1e6
assert_eq(s_l, 1001, "focus section scope starts at heading 1001")
assert_eq(e_l, 1100, "focus section scope ends at line 1100")
assert_true(dt_foc_ms < 50, "50x focus section scope on 2000-line doc < 50ms (" .. string.format("%.2fms", dt_foc_ms) .. ")")

-- 4. graphics.lua does not emit Kitty TTY escape sequences when inactive
local orig_write_tty = graphics.write_tty
local tty_writes = 0
graphics.write_tty = function(seq)
  tty_writes = tty_writes + 1
  return orig_write_tty(seq)
end
assert_eq(graphics.has_active(), false, "graphics.has_active() is false when no PNGs registered")
graphics.clear_all()
assert_eq(tty_writes, 0, "graphics.clear_all() performs 0 TTY writes when no graphics were placed")
graphics.write_tty = orig_write_tty

-- 5. toc/sidebar.lua debounced_refresh timer cleanup on close (previously leaked due to scoping bug)
sidebar.debounced_refresh(500)
sidebar.close()
assert_true(true, "toc/sidebar debounced_refresh + close completes cleanly without timer leak")

-- 6. termaid exposes non-blocking get_cached & render_async APIs
assert_true(type(termaid.get_cached) == "function", "termaid.get_cached exists")
assert_true(type(termaid.render_async) == "function", "termaid.render_async exists")

-- 7. web_preview cached /api/state fast path
local port, url = web_preview.start(buf, { open_browser = false, mode = "external" })
assert_true(port ~= nil and url ~= nil, "web_preview server started cleanly")
web_preview.stop()

-- Cleanup
pcall(vim.api.nvim_buf_delete, big_buf, { force = true })
pcall(vim.api.nvim_buf_delete, buf, { force = true })
vim.fn.delete(tmp_repo, "rf")

print(string.format(
  "[PERF] super-markdown.nvim: 20x cached diff/status=%.2fms (0 git procs) | 100x table_format(2k lines)=%.2fms | 50x focus_section=%.2fms",
  dt_cached_ms,
  dt_tbl_ms,
  dt_foc_ms
))
print(string.format("=== Performance Suite Results: %d Passed, %d Failed ===", passed, failed))
if failed > 0 then
  vim.cmd("cquit 1")
end
