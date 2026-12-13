local analyzer = require("super-markdown.spec.analyzer")
local skim = require("super-markdown.skim")

local M = {}

local cache = {} -- bufnr -> { text = string, last_change = number }

function M.cleanup_buffer(bufnr)
  if bufnr then
    cache[bufnr] = nil
  end
end

--- Get formatted statusline / winbar string for active markdown spec buffer
--- @param bufnr? number
--- @return string
function M.get_status(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then return "" end

  local ft = vim.bo[bufnr].filetype
  if ft ~= "" and ft ~= "markdown" and ft ~= "md" and ft ~= "markdown.mdx" then
    return ""
  end

  local tick = vim.b[bufnr].changedtick or 0
  local ok_df, diff_mod = pcall(require, "super-markdown.spec.diff")
  local diff_on = (ok_df and diff_mod.is_enabled and diff_mod.is_enabled(bufnr)) or false
  local base_ref = (ok_df and diff_mod.get_base_mode and diff_mod.get_base_mode(bufnr)) or ""
  local diff_gen = (ok_df and diff_mod.get_cache_generation and diff_mod.get_cache_generation()) or 0
  local cached = cache[bufnr]
  if cached and cached.tick == tick and cached.skim == skim.is_enabled(bufnr) and cached.diff_on == diff_on and cached.base_ref == base_ref and cached.diff_gen == diff_gen then
    return cached.text
  end

  local ok, analysis = pcall(analyzer.analyze, bufnr)
  if not ok or not analysis then return "" end

  local meta = analysis.metadata or {}
  local t = analysis.totals or {}
  local status_name = meta.status or "DRAFT"

  local parts = {}
  table.insert(parts, string.format("󰍔 Spec: %d%% [%s]", analysis.readiness or 100, status_name))

  if t.total_tasks and t.total_tasks > 0 then
    table.insert(parts, string.format("󰄵 %d/%d", t.checked or 0, t.total_tasks))
  end

  if t.important and t.important > 0 then
    table.insert(parts, string.format("󰀦 %d", t.important))
  end

  if t.risks and t.risks > 0 then
    table.insert(parts, string.format("󰳦 %d", t.risks))
  end

  if t.question and t.question > 0 then
    table.insert(parts, string.format("󰋽 %d", t.question))
  end

  if diff_on and ok_df and diff_mod.compute_diff then
    local is_interactive = #vim.api.nvim_list_uis() > 0
    local hunks = diff_mod.compute_diff(bufnr, base_ref, { non_blocking = is_interactive }) or {}
    local staged = diff_mod.get_staged_summary and diff_mod.get_staged_summary(bufnr, { non_blocking = is_interactive }) or nil
    local base_lbl = (base_ref == "index") and "Idx" or base_ref
    if staged and staged.hunk_count > 0 and base_ref == "index" then
      table.insert(parts, string.format("󰜥 %s:%d/%d", base_lbl, #hunks, #hunks + staged.hunk_count))
    else
      table.insert(parts, string.format("󰜥 %s:%d", base_lbl, #hunks))
    end
  end

  if skim.is_enabled(bufnr) then
    table.insert(parts, "[SKIM]")
  end

  local result = table.concat(parts, " │ ")
  cache[bufnr] = {
    tick = tick,
    skim = skim.is_enabled(bufnr),
    diff_on = diff_on,
    base_ref = base_ref,
    diff_gen = diff_gen,
    text = result,
  }

  return result
end

return M
