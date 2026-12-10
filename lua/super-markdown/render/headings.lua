local M = {}

function M.render(bufnr, ns_id, lnum, line, opts, sec_info, win_w)
  if not opts or not opts.enabled then return end

  -- Match heading: ^(#+)%s+(.*)$
  local hashes, title_text = line:match("^(#+)%s+(.*)$")
  if not hashes or #hashes > 6 then return end

  local level = #hashes
  local icon = opts.icons[level] or "󰲡 "
  local fg_hl = opts.foregrounds[level] or "SuperMarkdownH1"
  local bg_hl = opts.backgrounds[level] or "SuperMarkdownH1Bg"
  local style = opts.style or "editorial"
  local is_editorial = (style ~= "minimal")

  if not win_w or win_w <= 0 then
    local win = vim.fn.bufwinid(bufnr)
    win_w = (win and win ~= -1 and vim.api.nvim_win_is_valid(win)) and vim.api.nvim_win_get_width(win) or 80
  end
  local rule_w = math.max(36, math.min(win_w - 6, 88))

  local virt_chunks = {}
  if is_editorial then
    if level == 1 then
      table.insert(virt_chunks, { "┃ ", "SuperMarkdownH1Border" })
    elseif level == 2 then
      table.insert(virt_chunks, { "▌ ", "SuperMarkdownH2Border" })
    elseif level == 3 then
      table.insert(virt_chunks, { "▎ ", "SuperMarkdownH3Border" })
    else
      local indent_pad = string.rep(" ", math.max(1, level - 2))
      table.insert(virt_chunks, { indent_pad, fg_hl })
    end
  else
    local indent_pad = string.rep(" ", math.max(0, level - 1))
    if indent_pad ~= "" then
      table.insert(virt_chunks, { indent_pad, fg_hl })
    end
  end

  if opts.folder_icon == true then
    local open_icon = opts.open_folder_icon or "󰝰 "
    table.insert(virt_chunks, { open_icon, "SuperMarkdownFolderOpen" })
  end
  table.insert(virt_chunks, { icon, fg_hl })

  -- Vertical breathing room & editorial structural borders above major headings
  local spacing_above = 0
  if opts.spacing ~= nil then
    if type(opts.spacing) == "table" and opts.spacing.above then
      spacing_above = opts.spacing.above
    elseif opts.spacing == true then
      spacing_above = (level <= 2) and 1 or 0
    end
  else
    spacing_above = (level <= 2) and 1 or 0
  end

  local virt_lines_top = nil
  if spacing_above > 0 and lnum > 0 then
    virt_lines_top = {}
    for _ = 1, spacing_above do
      table.insert(virt_lines_top, { { "", "" } })
    end
  end
  if is_editorial and level == 1 then
    virt_lines_top = virt_lines_top or {}
    table.insert(virt_lines_top, { { "┏" .. string.rep("━", rule_w - 2) .. "┓", "SuperMarkdownH1Border" } })
  end

  local virt_lines_bottom = nil
  if is_editorial then
    if level == 1 then
      virt_lines_bottom = {
        { { "┗" .. string.rep("━", rule_w - 2) .. "┛", "SuperMarkdownH1Border" } },
      }
    elseif level == 2 then
      virt_lines_bottom = {
        { { string.rep("═", rule_w), "SuperMarkdownH2Border" } },
      }
    elseif level == 3 then
      local title_w = math.max(12, math.min(rule_w, vim.fn.strdisplaywidth(title_text or "") + 5))
      virt_lines_bottom = {
        { { string.rep("─", title_w), "SuperMarkdownH3Border" } },
      }
    end
  end

  -- Replace the leading hashes and space with heading level icon and highlight heading text
  pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, 0, {
    end_col = #hashes + 1,
    conceal = "",
    virt_text = virt_chunks,
    virt_text_pos = "inline",
    virt_lines = virt_lines_top,
    virt_lines_above = true,
    line_hl_group = (is_editorial and level <= 3 or level <= 2) and bg_hl or nil,
    priority = 100,
  })
  if virt_lines_bottom then
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, 0, {
      virt_lines = virt_lines_bottom,
      virt_lines_above = false,
      priority = 96,
    })
  end
  pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, #hashes + 1, {
    end_col = #line,
    hl_group = fg_hl,
    priority = 95,
  })

  -- Render Spec Progress & Traceability Badges at end of heading line
  if opts.spec_badges ~= false and sec_info and sec_info.counts then
    local c = sec_info.counts
    local badges = {}

    -- Human Review Status (including REQ-08 Approval Drift detection)
    if sec_info.approval_stale then
      table.insert(badges, { "  󰀦 STALE APPROVAL", "SuperMarkdownReviewRejected" })
    elseif sec_info.review_status == "APPROVED" then
      table.insert(badges, { "  󰄵 APPROVED", "SuperMarkdownReviewApproved" })
    elseif sec_info.review_status == "REJECTED" then
      table.insert(badges, { "  󰀦 REVISION", "SuperMarkdownReviewRejected" })
    end

    if c.total_tasks and c.total_tasks > 0 then
      local done = c.checked or 0
      local hl = (done == c.total_tasks) and "SuperMarkdownCheckboxChecked" or "SuperMarkdownCheckboxProgress"
      table.insert(badges, { string.format("  󰄵 %d/%d", done, c.total_tasks), hl })
    end

    if c.important and c.important > 0 then
      table.insert(badges, { string.format("  󰀦 %d", c.important), "SuperMarkdownCheckboxImportant" })
    end

    if c.question and c.question > 0 then
      table.insert(badges, { string.format("  󰋽 %d", c.question), "SuperMarkdownCheckboxQuestion" })
    end

    if c.risks and c.risks > 0 then
      table.insert(badges, { string.format("  󰳦 %d risk%s", c.risks, c.risks > 1 and "s" or ""), "SuperMarkdownRiskHigh" })
    end

    if c.scenarios and c.scenarios > 0 then
      table.insert(badges, { string.format("  󰄵 %d AC", c.scenarios), "SuperMarkdownH3" })
    end

    if sec_info.refs and #sec_info.refs > 0 then
      local has_impl, has_test = false, false
      for _, r in ipairs(sec_info.refs) do
        if r.role == "impl" then has_impl = true end
        if r.role == "test" then has_test = true end
      end
      if has_impl then
        table.insert(badges, { "  󰅩 impl", "SuperMarkdownSpecBadgeImpl" })
      end
      if has_test then
        table.insert(badges, { "  󰙨 test", "SuperMarkdownSpecBadgeTest" })
      end
    end

    if #badges > 0 then
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, 0, {
        virt_text = badges,
        virt_text_pos = "eol",
        priority = 95,
      })
    end
  end
end

return M
