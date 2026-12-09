local config = require("super-markdown.config")
local analyzer = require("super-markdown.spec.analyzer")

local M = {}

function M.is_markdown_buf(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local ft = vim.bo[bufnr].filetype
  if ft == "supermarkdown_preview" or ft == "supermarkdown_toc" then
    return true
  end
  if ft == "markdown" or ft == "markdown.mdx" or ft == "md" then
    return true
  end
  local fts = (config.options and config.options.filetypes) or { "markdown", "md", "markdown.mdx" }
  if vim.tbl_contains(fts, ft) then
    return true
  end
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name:match("%.md$") or name:match("%.markdown$") or name:match("%.mdx$") then
    return true
  end
  return false
end

function M.resolve_markdown_buf(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    local ft = vim.bo[bufnr].filetype
    if ft == "supermarkdown_preview" or ft == "supermarkdown_toc" then
      local ok_p, pp = pcall(require, "super-markdown.preview_pane")
      if ok_p and pp.get_source_buf then
        local sbuf = pp.get_source_buf()
        if sbuf and vim.api.nvim_buf_is_valid(sbuf) then
          return sbuf
        end
      end
      local ok_s, sb = pcall(require, "super-markdown.toc.sidebar")
      if ok_s and sb.get_source_buf then
        local sbuf = sb.get_source_buf()
        if sbuf and vim.api.nvim_buf_is_valid(sbuf) then
          return sbuf
        end
      end
    end
  end
  return bufnr
end

local headings_cache = {} -- bufnr -> { tick = number, diff_on = boolean, base_ref = string, headings = table }

function M.invalidate_cache(bufnr)
  if bufnr then
    headings_cache[bufnr] = nil
  else
    headings_cache = {}
  end
end

function M.get_headings(bufnr)
  bufnr = M.resolve_markdown_buf(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return {}
  end

  local ok_df, diff_mod = pcall(require, "super-markdown.spec.diff")
  local diff_on = (ok_df and diff_mod.is_enabled and diff_mod.is_enabled(bufnr)) or false
  local base_ref = (ok_df and diff_mod.get_base_mode and diff_mod.get_base_mode(bufnr)) or ""
  local tick = vim.api.nvim_buf_get_changedtick(bufnr)
  local cached = headings_cache[bufnr]
  if cached and cached.tick == tick and cached.diff_on == diff_on and cached.base_ref == base_ref then
    return cached.headings
  end

  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local headings = {}
  local icons = config.options.render.headings.icons or { "󰲡 ", "󰲣 ", "󰲥 ", "󰲧 ", "󰲩 ", "󰲫 " }

  local sec_by_lnum = {}
  local ok_an, analysis = pcall(analyzer.analyze, bufnr)
  if ok_an and analysis and analysis.sections then
    for _, sec in ipairs(analysis.sections) do
      sec_by_lnum[sec.lnum] = sec
    end
  end

  local sec_diffs = {}
  if diff_on and diff_mod.get_section_diffs then
    pcall(function()
      sec_diffs = diff_mod.get_section_diffs(bufnr) or {}
    end)
  end

  local in_codeblock = false

  for lnum, line in ipairs(lines) do
    if line:match("^%s*```") then
      in_codeblock = not in_codeblock
    elseif not in_codeblock then
      local hashes, title = line:match("^(#+)%s+(.*)$")
      if hashes and #hashes <= 6 and title then
        local level = #hashes
        local icon = icons[level] or "󰲡 "
        local indent = string.rep("  ", level - 1)
        local clean_title = vim.trim(title)

        local badge = ""
        local sec = sec_by_lnum[lnum]
        if sec and sec.counts then
          local c = sec.counts
          local parts = {}
          if c.total_tasks and c.total_tasks > 0 then
            table.insert(parts, string.format("%d/%d✓", c.checked or 0, c.total_tasks))
          end
          if c.important and c.important > 0 then
            table.insert(parts, string.format("!%d", c.important))
          end
          if c.question and c.question > 0 then
            table.insert(parts, string.format("?%d", c.question))
          end

          -- Agent spec diff changes
          local sd = sec_diffs[lnum]
          if sd and (sd.added > 0 or sd.modified > 0 or sd.deleted > 0) then
            local d_parts = {}
            if sd.added > 0 then table.insert(d_parts, "+" .. sd.added) end
            if sd.modified > 0 then table.insert(d_parts, "~" .. sd.modified) end
            if sd.deleted > 0 then table.insert(d_parts, "-" .. sd.deleted) end
            table.insert(parts, "󰜥 " .. table.concat(d_parts, " "))
          end

          -- Human approval / revision status (including Approval Drift)
          if sec.approval_stale then
            table.insert(parts, "󰀦 STALE")
          else
            local next_line = lines[lnum + 1] or ""
            if next_line:match("^>%s*%[!APPROVED%]") then
              table.insert(parts, "󰄵 APPROVED")
            elseif next_line:match("^>%s*%[!REJECTED%]") then
              table.insert(parts, "󰀦 REVISION")
            end
          end

          if #parts > 0 then
            badge = " [" .. table.concat(parts, " · ") .. "]"
          end
        end

        local display = string.format("%s%s%s%s", indent, icon, clean_title, badge)

        table.insert(headings, {
          lnum = lnum,
          level = level,
          title = clean_title,
          icon = icon,
          badge = badge,
          display = display,
          bufnr = bufnr,
          line = line,
        })
      end
    end
  end

  headings_cache[bufnr] = { tick = tick, diff_on = diff_on, base_ref = base_ref, headings = headings }
  return headings
end

return M
