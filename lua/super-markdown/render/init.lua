local config = require("super-markdown.config")
local headings = require("super-markdown.render.headings")
local checkboxes = require("super-markdown.render.checkboxes")
local lists = require("super-markdown.render.lists")
local inline_code = require("super-markdown.render.inline_code")
local callouts = require("super-markdown.render.callouts")
local tables = require("super-markdown.render.tables")
local codeblocks = require("super-markdown.render.codeblocks")
local divider = require("super-markdown.render.divider")
local links = require("super-markdown.render.links")
local spec_tags = require("super-markdown.render.spec_tags")
local fluff = require("super-markdown.render.fluff")
local risks = require("super-markdown.render.risks")
local bdd = require("super-markdown.render.bdd")
local skim = require("super-markdown.skim")
local analyzer = require("super-markdown.spec.analyzer")

local mermaid = require("super-markdown.mermaid")

local M = {}

local NS_ID = vim.api.nvim_create_namespace("super_markdown_render")
local buf_states = {} -- bufnr -> { enabled = bool, timer = uv_timer }

function M.get_namespace()
  return NS_ID
end

function M.is_enabled(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if buf_states[bufnr] == nil then
    return config.options.render.enabled
  end
  return buf_states[bufnr].enabled
end

function M.set_enabled(bufnr, state)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not buf_states[bufnr] then
    buf_states[bufnr] = {}
  end
  buf_states[bufnr].enabled = state
  if state then
    buf_states[bufnr].last_render_key = nil
    M.render(bufnr, true)
  else
    M.clear(bufnr)
  end
end

function M.is_auto_render_enabled()
  local r_opts = (config.options and config.options.render) or {}
  return r_opts.auto_render ~= false
end

function M.set_auto_render(val)
  config.options.render = config.options.render or {}
  if val == nil or val == "" or val == "toggle" then
    config.options.render.auto_render = not M.is_auto_render_enabled()
  elseif type(val) == "string" then
    local v = val:lower()
    if v == "on" or v == "true" or v == "1" or v == "enable" then
      config.options.render.auto_render = true
    elseif v == "off" or v == "false" or v == "0" or v == "disable" then
      config.options.render.auto_render = false
    else
      vim.notify("SuperMarkdown: Invalid auto_render value '" .. val .. "' (use: on, off, toggle)", vim.log.levels.WARN)
      return
    end
  else
    config.options.render.auto_render = val == true
  end

  local enabled = M.is_auto_render_enabled()
  if enabled then
    local cur = vim.api.nvim_get_current_buf()
    if vim.api.nvim_buf_is_valid(cur) and M.is_enabled(cur) then
      M.render(cur, true)
    end
    local pp = package.loaded["super-markdown.preview_pane"]
    if pp and pp.is_open and pp.is_open() then
      pp.refresh(true)
    end
  end
  vim.notify(
    "SuperMarkdown: Edit Auto-Render ➔ " .. (enabled and "ON 󰄵" or "OFF 󰄱 (renders on save / manual)"),
    vim.log.levels.INFO
  )
end

function M.toggle_auto_render()
  M.set_auto_render("toggle")
end

function M.toggle(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local current = M.is_enabled(bufnr)
  M.set_enabled(bufnr, not current)
  vim.notify(
    "SuperMarkdown: Rendering " .. (not current and "Enabled 󰄵" or "Disabled 󰄱"),
    vim.log.levels.INFO
  )
end

function M.clear(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if buf_states[bufnr] then
    buf_states[bufnr].last_render_key = nil
  end
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, NS_ID, 0, -1)
    if mermaid.get_namespace then
      vim.api.nvim_buf_clear_namespace(bufnr, mermaid.get_namespace(), 0, -1)
    end
    if mermaid.graphics and mermaid.graphics.clear_buffer then
      mermaid.graphics.clear_buffer(bufnr)
    end
    skim.clear(bufnr)
  end
end

--- Suppress conflicting inline markdown renderers (render-markdown.nvim, markview.nvim)
--- on managed buffers so overlay extmarks from another renderer cannot eat text after concealed bullets.
function M.suppress_conflicting_renderers(bufnr)
  local r_opts = (config.options and config.options.render) or {}
  if r_opts.disable_conflicting_renderers == false then
    return
  end
  if not (bufnr and vim.api.nvim_buf_is_valid(bufnr)) then
    return
  end

  local rm = package.loaded["render-markdown"]
  if type(rm) == "table" then
    if type(rm.buf_disable) == "function" then
      pcall(vim.api.nvim_buf_call, bufnr, function()
        pcall(rm.buf_disable)
      end)
    end
  end

  local mv = package.loaded["markview"]
  if type(mv) == "table" and type(mv.commands) == "table" and type(mv.commands.detach) == "function" then
    pcall(mv.commands.detach, bufnr)
  end

  -- Only sweep namespaces when a conflicting renderer is loaded or on first pass for this buffer
  if rm ~= nil or mv ~= nil or not (buf_states[bufnr] and buf_states[bufnr].conflict_swept) then
    local ok_ns, namespaces = pcall(vim.api.nvim_get_namespaces)
    if ok_ns and type(namespaces) == "table" then
      for name, id in pairs(namespaces) do
        local lname = type(name) == "string" and name:lower() or ""
        if lname:find("render.markdown", 1, true) or lname:find("render-markdown", 1, true) or lname:find("markview", 1, true) then
          pcall(vim.api.nvim_buf_clear_namespace, bufnr, id, 0, -1)
        end
      end
    end
    if buf_states[bufnr] then
      buf_states[bufnr].conflict_swept = true
    end
  end
end

function M.render(bufnr, force)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  if not M.is_enabled(bufnr) then return end

  M.suppress_conflicting_renderers(bufnr)

  local r_opts = (config.options and config.options.render) or {}
  local m_opts = (config.options and config.options.mermaid) or {}
  local active_renderer = mermaid.get_active_renderer and mermaid.get_active_renderer() or "internal"
  local pp = package.loaded["super-markdown.preview_pane"]
  local wp = package.loaded["super-markdown.web_preview"]
  local pp_open = ((pp and pp.is_open and pp.is_open()) or (wp and wp.is_terminal_open and wp.is_terminal_open())) and true or false
  local tick = vim.api.nvim_buf_get_changedtick(bufnr)
  local render_key = string.format(
    "%d:%s:%s:%s:%s:%s",
    tick,
    tostring(active_renderer),
    tostring(pp_open),
    tostring(skim.is_enabled(bufnr)),
    tostring(m_opts.enabled ~= false),
    tostring(m_opts.inline ~= false)
  )

  if not buf_states[bufnr] then
    buf_states[bufnr] = { enabled = config.options.render.enabled }
  end
  if not force and buf_states[bufnr].last_render_key == render_key then
    -- Buffer & render state unchanged: skip full re-render; only sync cached PNG placement if needed
    if active_renderer == "mmdc" and not pp_open and mermaid.graphics and mermaid.graphics.sync_window then
      local w = vim.fn.bufwinid(bufnr)
      if w ~= -1 and vim.api.nvim_win_is_valid(w) then
        mermaid.graphics.sync_window(w)
      end
    end
    return
  end
  buf_states[bufnr].last_render_key = render_key

  -- Apply buffer window display settings and cache window width once for headings/dividers
  local win = vim.fn.bufwinid(bufnr)
  local win_w = 80
  if win and win ~= -1 and vim.api.nvim_win_is_valid(win) then
    pcall(vim.api.nvim_set_option_value, "conceallevel", r_opts.conceallevel or 2, { win = win })
    pcall(vim.api.nvim_set_option_value, "concealcursor", r_opts.concealcursor or "nc", { win = win })
    win_w = vim.api.nvim_win_get_width(win)
  end

  -- Clear previous decorations (both render and standalone mermaid namespaces)
  vim.api.nvim_buf_clear_namespace(bufnr, NS_ID, 0, -1)
  if mermaid.get_namespace then
    vim.api.nvim_buf_clear_namespace(bufnr, mermaid.get_namespace(), 0, -1)
  end

  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local line_count = #lines

  -- Prevent Neovim 0.11 Treesitter markdown conceal_lines from collapsing code fences
  -- and hiding attached Mermaid diagrams or code block banners when cursor moves away
  local fence_rows = nil
  for idx_l = 0, line_count - 1 do
    local l_str = lines[idx_l + 1] or ""
    if l_str:match("^%s*```") or l_str:match("^%s*~~~") then
      fence_rows = fence_rows or {}
      table.insert(fence_rows, idx_l)
    end
  end
  if fence_rows then
    pcall(function()
      local ts_ns = vim.api.nvim_create_namespace("nvim.treesitter.highlighter")
      for _, idx_l in ipairs(fence_rows) do
        vim.api.nvim_buf_clear_namespace(bufnr, ts_ns, idx_l, idx_l + 1)
        vim.api.nvim_buf_set_extmark(bufnr, ts_ns, idx_l, 0, {})
      end
    end)
  end

  -- Pre-compute section analysis for heading progress & traceability badges
  local sec_by_lnum = {}
  local ok_an, analysis = pcall(analyzer.analyze, bufnr)
  if ok_an and analysis and analysis.sections then
    for _, sec in ipairs(analysis.sections) do
      sec_by_lnum[sec.lnum] = sec
    end
  end

  local prev_callout = nil
  local in_codeblock = nil
  local lnum = 0

  while lnum < line_count do
    local line = lines[lnum + 1]

    -- 1. Codeblocks
    local was_in_codeblock = in_codeblock ~= nil
    in_codeblock = codeblocks.render(bufnr, NS_ID, lnum, line, in_codeblock, r_opts.codeblocks)

    if not in_codeblock and not was_in_codeblock then
      -- 2. Tables: check if start of a contiguous table block
      if tables.is_table_row(line) then
        local tbl_start = lnum
        local tbl_end = lnum
        while tbl_end + 1 < line_count and tables.is_table_row(lines[tbl_end + 2]) do
          tbl_end = tbl_end + 1
        end

        tables.render_block(bufnr, NS_ID, tbl_start, tbl_end, lines, r_opts.tables)
        -- Render inline links, spec tags, and inline code pills inside table rows as well
        for tl = tbl_start, tbl_end do
          local tline = lines[tl + 1]
          if not tables.is_table_separator(tline) then
            if tline:find("[", 1, true) or tline:find("http", 1, true) then
              links.render(bufnr, NS_ID, tl, tline, r_opts.links)
            end
            if tline:find("@", 1, true) or tline:find("-", 1, true) or tline:find(":", 1, true) then
              spec_tags.render(bufnr, NS_ID, tl, tline, r_opts.spec_tags)
            end
            if tline:find("`", 1, true) then
              inline_code.render(bufnr, NS_ID, tl, tline, r_opts.inline_code)
            end
          end
        end
        lnum = tbl_end + 1
      elseif line == "" then
        prev_callout = nil
        lnum = lnum + 1
      else
        -- 3. Headings (with spec progress & traceability badges)
        if line:byte(1) == 35 then -- '#'
          headings.render(bufnr, NS_ID, lnum, line, r_opts.headings, sec_by_lnum[lnum + 1], win_w)
        end

        -- 4. Checkboxes & Tasks
        if line:find("[", 1, true) then
          checkboxes.render(bufnr, NS_ID, lnum, line, r_opts.checkboxes)
        end

        -- 5. Bullet Lists, Indent Guides, Ordered Lists & Key-Value Contrast
        lists.render(bufnr, NS_ID, lnum, line, r_opts.lists)

        -- 6. Callouts & Blockquotes
        if prev_callout ~= nil or line:find(">", 1, true) then
          prev_callout = callouts.render(bufnr, NS_ID, lnum, line, prev_callout, r_opts.callouts)
        end

        -- 7. Dividers
        divider.render(bufnr, NS_ID, lnum, line, r_opts.dividers, win_w)

        -- 8. Links
        if line:find("[", 1, true) or line:find("http", 1, true) then
          links.render(bufnr, NS_ID, lnum, line, r_opts.links)
        end

        -- 9. Spec Tags (@impl, @test, REQ-IDs, Document Status)
        if line:find("@", 1, true) or line:find("-", 1, true) or line:find(":", 1, true) then
          spec_tags.render(bufnr, NS_ID, lnum, line, r_opts.spec_tags)
        end

        -- 10. Inline Code Pills
        if line:find("`", 1, true) then
          inline_code.render(bufnr, NS_ID, lnum, line, r_opts.inline_code)
        end

        -- 11. Acceptance Criteria & BDD Scenarios (Given/When/Then)
        bdd.render(bufnr, NS_ID, lnum, line, r_opts.bdd)

        -- 12. Critical Risk & Destructive Operation Radar
        risks.render(bufnr, NS_ID, lnum, line, r_opts.risks)

        -- 13. AI Fluff & Boilerplate Radar
        fluff.render(bufnr, NS_ID, lnum, line, r_opts.fluff)

        lnum = lnum + 1
      end
    else
      lnum = lnum + 1
    end
  end

  -- 8. Render Mermaid diagrams automatically in line
  if config.options.mermaid and config.options.mermaid.enabled ~= false and config.options.mermaid.inline ~= false then
    mermaid.render_inline(bufnr, NS_ID, config.options.mermaid)
  elseif mermaid.graphics and mermaid.graphics.clear_buffer then
    mermaid.graphics.clear_buffer(bufnr)
  end

  -- 9. Refresh Executive Skim Mode if enabled
  if skim.is_enabled(bufnr) then
    skim.render(bufnr)
  end
end

function M.debounced_render(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not buf_states[bufnr] then
    buf_states[bufnr] = { enabled = config.options.render.enabled }
  end

  local state = buf_states[bufnr]
  if state.timer then
    state.timer:stop()
  else
    state.timer = vim.uv.new_timer()
  end

  state.timer:start(
    config.options.debounce_ms,
    0,
    vim.schedule_wrap(function()
      if vim.api.nvim_buf_is_valid(bufnr) then
        M.render(bufnr)
      end
    end)
  )
end

function M.attach(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then return end

  pcall(function()
    vim.bo[bufnr].autoread = true
  end)

  M.render(bufnr)

  local group = vim.api.nvim_create_augroup("SuperMarkdownRender_" .. bufnr, { clear = true })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufWinEnter", "BufReadPost", "BufWritePost", "FileChangedShellPost" }, {
    group = group,
    buffer = bufnr,
    callback = function(ev)
      if (ev.event == "TextChanged" or ev.event == "TextChangedI") and not M.is_auto_render_enabled() then
        return
      end
      M.debounced_render(bufnr)
    end,
  })

  vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    group = group,
    buffer = bufnr,
    callback = function()
      if buf_states[bufnr] and buf_states[bufnr].timer then
        buf_states[bufnr].timer:stop()
        buf_states[bufnr].timer:close()
      end
      buf_states[bufnr] = nil
    end,
  })
end

return M
