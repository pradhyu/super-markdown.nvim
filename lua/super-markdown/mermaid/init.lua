local preview = require("super-markdown.mermaid.preview")
local ascii = require("super-markdown.mermaid.ascii")
local syntax = require("super-markdown.mermaid.syntax")
local termaid = require("super-markdown.mermaid.termaid")
local mmdc = require("super-markdown.mermaid.mmdc")
local graphics = require("super-markdown.mermaid.graphics")
local config = require("super-markdown.config")

local M = {}
M.syntax = syntax
M.termaid = termaid
M.mmdc = mmdc
M.graphics = graphics

local NS_ID = vim.api.nvim_create_namespace("super_markdown_mermaid")
local diagram_cache = {} -- key (renderer:hash) -> virt_lines

function M.clear_cache()
  diagram_cache = {}
  mmdc.clear_cache()
  if termaid.clear_cache then
    termaid.clear_cache()
  end
  if graphics.clear_png_cache then
    graphics.clear_png_cache()
  end
end

function M.get_active_renderer()
  local r = (config.options.mermaid and config.options.mermaid.renderer) or "auto"
  if r == "mmdc" then
    if mmdc.can_render() then
      return "mmdc"
    end
    return termaid.is_available() and "termaid" or "internal"
  elseif r == "termaid" then
    return "termaid"
  elseif r == "internal" then
    return "internal"
  else
    -- "auto": prefer termaid if installed, fallback to internal pure-Lua
    return termaid.is_available() and "termaid" or "internal"
  end
end

function M.set_renderer(name)
  if name == nil or name == "" then
    M.select_renderer()
    return true
  end
  if name ~= "auto" and name ~= "termaid" and name ~= "internal" and name ~= "mmdc" then
    vim.notify("SuperMarkdown: Invalid mermaid renderer '" .. tostring(name) .. "'. Choose 'auto', 'termaid', 'internal', or 'mmdc'.", vim.log.levels.WARN)
    return false
  end
  if name == "mmdc" then
    local ok, reason = mmdc.can_render()
    if not ok then
      if reason == "terminal_unsupported" then
        vim.notify("SuperMarkdown: 'mmdc' PNG renderer requires a graphics terminal (WezTerm, Ghostty/libghostty, or Kitty).", vim.log.levels.WARN)
      else
        vim.notify("SuperMarkdown: 'mmdc' CLI is not found in PATH. Install with `npm install -g @mermaid-js/mermaid-cli`.", vim.log.levels.WARN)
      end
      return false
    end
  end
  graphics.clear_all()
  config.options.mermaid.renderer = name
  diagram_cache = {}
  local active = M.get_active_renderer()
  vim.notify(string.format("SuperMarkdown: Mermaid renderer set to '%s' (active: %s) 󰡷", name, active), vim.log.levels.INFO)
  -- Re-render all loaded markdown buffers (not just current buf, which may be preview_pane or a float)
  local rendered_any = false
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) then
      local ft = vim.bo[b].filetype
      if ft == "markdown" or ft == "md" or ft == "markdown.mdx" then
        M.render_status(b)
        rendered_any = true
      end
    end
  end
  if not rendered_any then
    M.render_status()
  end
  local pp = package.loaded["super-markdown.preview_pane"]
  if pp and pp.is_open and pp.is_open() then
    pp.refresh(true)
  end
  if active ~= "mmdc" then
    vim.schedule(function()
      if M.get_active_renderer() ~= "mmdc" and not (preview.is_open and preview.is_open()) then
        graphics.clear_all()
      end
    end)
  end
  return true
end

function M.select_renderer()
  local active = M.get_active_renderer()
  local configured = (config.options.mermaid and config.options.mermaid.renderer) or "auto"
  local termaid_ok = termaid.is_available()
  local mmdc_ok, mmdc_info = mmdc.can_render()

  local mmdc_desc
  if mmdc_ok then
    mmdc_desc = string.format("PNG via mmdc (%s)", tostring(mmdc_info))
  elseif mmdc_info == "terminal_unsupported" then
    mmdc_desc = "unavailable — requires WezTerm, Ghostty/libghostty, or Kitty"
  else
    mmdc_desc = "unavailable — install @mermaid-js/mermaid-cli"
  end

  local items = {
    {
      id = "termaid",
      label = string.format(
        "termaid  — %s%s",
        termaid_ok and "CLI Unicode renderer (available)" or "not installed (pip install termaid)",
        active == "termaid" and " [active]" or ""
      ),
    },
    {
      id = "internal",
      label = string.format(
        "internal — Built-in pure-Lua ASCII/Unicode renderer%s",
        active == "internal" and " [active]" or ""
      ),
    },
    {
      id = "mmdc",
      label = string.format(
        "mmdc     — %s%s",
        mmdc_desc,
        active == "mmdc" and " [active]" or ""
      ),
    },
    {
      id = "auto",
      label = string.format(
        "auto     — Auto-select (prefers termaid, else internal)%s",
        configured == "auto" and " [configured]" or ""
      ),
    },
  }

  vim.ui.select(items, {
    prompt = "Select Mermaid Renderer:",
    format_item = function(item)
      return item.label
    end,
  }, function(choice)
    if choice and choice.id then
      M.set_renderer(choice.id)
    end
  end)
end

function M.get_available_renderers()
  local list = {}
  if termaid.is_available() then
    table.insert(list, "termaid")
  end
  table.insert(list, "internal")
  if mmdc.can_render() then
    table.insert(list, "mmdc")
  end
  return list
end

function M.toggle_renderer()
  local active = M.get_active_renderer()
  local avail = M.get_available_renderers()
  if #avail <= 1 then
    vim.notify("SuperMarkdown: Only 'internal' Mermaid renderer is available. Install 'termaid' (`pip install termaid`) or 'mmdc' (`npm i -g @mermaid-js/mermaid-cli` in WezTerm/Ghostty/libghostty).", vim.log.levels.WARN)
    return
  end
  local idx = 1
  for i, r in ipairs(avail) do
    if r == active then
      idx = i
      break
    end
  end
  local next_renderer = avail[(idx % #avail) + 1]
  M.set_renderer(next_renderer)
end

function M.get_namespace()
  return NS_ID
end

function M.get_blocks(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local blocks = {}
  local in_block = false
  local start_lnum = 0
  local code_lines = {}

  for lnum, line in ipairs(lines) do
    if not in_block and line:match("^%s*```mermaid") then
      in_block = true
      start_lnum = lnum
      code_lines = {}
    elseif in_block and line:match("^%s*```%s*$") then
      in_block = false
      table.insert(blocks, {
        index = #blocks + 1,
        start_lnum = start_lnum,
        end_lnum = lnum,
        code = table.concat(code_lines, "\n"),
      })
    elseif in_block then
      table.insert(code_lines, line)
    end
  end

  return blocks
end

function M.get_block_at_cursor(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local cursor_line = vim.api.nvim_win_get_cursor(0)[1]
  local blocks = M.get_blocks(bufnr)

  for _, block in ipairs(blocks) do
    if cursor_line >= block.start_lnum and cursor_line <= block.end_lnum then
      return block
    end
  end

  if #blocks > 0 then
    local closest = blocks[1]
    local min_dist = math.abs(cursor_line - closest.start_lnum)
    for i = 2, #blocks do
      local dist = math.abs(cursor_line - blocks[i].start_lnum)
      if dist < min_dist then
        min_dist = dist
        closest = blocks[i]
      end
    end
    return closest
  end

  return nil
end

function M.preview_under_cursor(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local block = M.get_block_at_cursor(bufnr)
  if not block then
    vim.notify("SuperMarkdown: No Mermaid diagram block found in buffer", vim.log.levels.WARN)
    return
  end

  preview.open(block.code, { bufnr = bufnr, diagram_index = block.index })
end

function M.export_pngs(bufnr)
  return mmdc.export_buffer(bufnr or vim.api.nvim_get_current_buf())
end

function M.open_under_cursor_in_buffer(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local block = M.get_block_at_cursor(bufnr)
  if not block then
    vim.notify("SuperMarkdown: No Mermaid diagram block found in buffer", vim.log.levels.WARN)
    return
  end
  local m_opts = { bufnr = bufnr, diagram_index = block.index }
  local cached = mmdc.get_cached_png(block.code, m_opts)
  if cached then
    preview.open_png_in_buffer(cached, { split = "tab" })
    return
  end
  if not mmdc.is_available() then
    vim.notify("SuperMarkdown: 'mmdc' CLI is not installed — cannot generate PNG.", vim.log.levels.WARN)
    return
  end
  vim.notify("SuperMarkdown: Rendering Mermaid PNG to .mmdc/ ...", vim.log.levels.INFO)
  mmdc.compile(block.code, m_opts, function(err, res)
    if not err and res and res.png then
      preview.open_png_in_buffer(res.png, { split = "tab" })
    else
      vim.notify("SuperMarkdown: " .. tostring(err or "mmdc PNG conversion failed"), vim.log.levels.WARN)
    end
  end)
end

--- Suppress snacks.image inline document rendering on managed markdown buffers
--- Prevents duplicate Mermaid rendering (e.g. Termaid + snacks.image PNG) in LazyVim/Omarchy setups.
--- @param bufnr number|nil
local _snacks_disabled_global = false

function M.suppress_snacks_image(bufnr)
  local m_opts = (config.options and config.options.mermaid) or {}
  if m_opts.disable_snacks_image == false then
    return
  end

  if bufnr and vim.api.nvim_buf_is_valid(bufnr) and vim.b[bufnr]._sm_snacks_suppressed then
    return
  end

  -- 1. Disable snacks.image inline doc config if Snacks is already loaded
  if not _snacks_disabled_global then
    local snacks_global = rawget(_G, "Snacks")
    local snacks_img = (type(snacks_global) == "table" and snacks_global.image)
      or package.loaded["snacks.image"]
    if type(snacks_img) == "table" then
      local img_cfg = snacks_img.config or package.loaded["snacks.image.config"]
      if type(img_cfg) == "table" and type(img_cfg.doc) == "table" then
        img_cfg.doc.inline = false
        img_cfg.doc.enabled = false
      end
      _snacks_disabled_global = true
    end
    local snacks_cfg_mod = package.loaded["snacks.image.config"]
    if type(snacks_cfg_mod) == "table" and type(snacks_cfg_mod.doc) == "table" then
      snacks_cfg_mod.doc.inline = false
      snacks_cfg_mod.doc.enabled = false
      _snacks_disabled_global = true
    end
  end

  if not (bufnr and vim.api.nvim_buf_is_valid(bufnr)) then
    return
  end
  vim.b[bufnr]._sm_snacks_suppressed = true

  -- 2. Mark buffer as already handled so snacks.image.doc.attach(buf) skips it
  pcall(function()
    vim.b[bufnr].snacks_image_attached = true
  end)

  -- 3. Remove any snacks.image autocmds already attached to this buffer
  local cleared_any = false
  local ok_ac, autocmds = pcall(vim.api.nvim_get_autocmds, { buffer = bufnr })
  if ok_ac and type(autocmds) == "table" then
    for _, ac in ipairs(autocmds) do
      local gname = type(ac.group_name) == "string" and ac.group_name:lower() or ""
      if gname:find("snacks", 1, true) and gname:find("image", 1, true) then
        if ac.id then
          pcall(vim.api.nvim_del_autocmd, ac.id)
          cleared_any = true
        end
      end
    end
  end

  -- 4. Clear any snacks.image extmark namespaces on this buffer
  local ok_ns, namespaces = pcall(vim.api.nvim_get_namespaces)
  if ok_ns and type(namespaces) == "table" then
    for name, id in pairs(namespaces) do
      local lname = type(name) == "string" and name:lower() or ""
      if lname:find("snacks", 1, true) and lname:find("image", 1, true) then
        local ok_marks, marks = pcall(vim.api.nvim_buf_get_extmarks, bufnr, id, 0, -1, {})
        if ok_marks and type(marks) == "table" and #marks > 0 then
          cleared_any = true
        end
        pcall(vim.api.nvim_buf_clear_namespace, bufnr, id, 0, -1)
      end
    end
  end

  -- 5. Clean any active snacks.image placements on this buffer
  if type(snacks_img) == "table" and type(snacks_img.placement) == "table" and type(snacks_img.placement.clean) == "function" then
    pcall(snacks_img.placement.clean, bufnr)
  end

  if cleared_any and M.get_active_renderer() ~= "mmdc" then
    graphics.clear_all()
  end
end

--- Render all Mermaid diagrams automatically in line into the buffer
function M.render_inline(bufnr, ns_id, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  ns_id = ns_id or NS_ID
  opts = opts or config.options.mermaid or {}

  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  M.suppress_snacks_image(bufnr)
  -- Always clear standalone mermaid namespace & active inline graphics so diagrams never duplicate
  pcall(vim.api.nvim_buf_clear_namespace, bufnr, NS_ID, 0, -1)
  graphics.clear_buffer(bufnr)
  -- Only delete individual mermaid mark IDs from the other namespace if we actually wrote to it previously
  if ns_id == NS_ID then
    local render_ns = vim.api.nvim_create_namespace("super_markdown_render")
    if vim.b[bufnr]._sm_mermaid_in_render_ns then
      for idx_clear = 1, (vim.b[bufnr]._sm_mermaid_count or 16) do
        pcall(vim.api.nvim_buf_del_extmark, bufnr, render_ns, 900000 + idx_clear * 2)
        pcall(vim.api.nvim_buf_del_extmark, bufnr, render_ns, 900000 + idx_clear * 2 + 1)
      end
      vim.b[bufnr]._sm_mermaid_in_render_ns = nil
    end
  else
    vim.b[bufnr]._sm_mermaid_in_render_ns = true
  end
  if opts.enabled == false or opts.inline == false then return end

  local blocks = M.get_blocks(bufnr)
  vim.b[bufnr]._sm_mermaid_count = #blocks
  local active_renderer = M.get_active_renderer()
  if active_renderer ~= "mmdc" and graphics.has_active and graphics.has_active() then
    graphics.clear_all()
  end
  local pp = package.loaded["super-markdown.preview_pane"]
  local wp = package.loaded["super-markdown.web_preview"]
  local preview_pane_open = (pp and pp.is_open and pp.is_open())
    or (wp and wp.is_terminal_open and wp.is_terminal_open())
    or false
  local has_mmdc_placements = false

  for b_idx, block in ipairs(blocks) do
    local code = block.code
    local hash = vim.fn.sha256(code)
    local cache_key = active_renderer .. ":" .. hash
    local virt_lines = nil

    if active_renderer == "mmdc" then
      local mmdc_opts = { bufnr = bufnr, diagram_index = b_idx }
      local cached_png = mmdc.get_cached_png(code, mmdc_opts)
      if cached_png then
        local winid = vim.fn.bufwinid(bufnr)
        local win_w = (winid ~= -1 and vim.api.nvim_win_is_valid(winid)) and vim.api.nvim_win_get_width(winid) or 80
        local max_cols = (config.options.mermaid.mmdc and config.options.mermaid.mmdc.max_cols) or math.max(24, win_w - 6)
        local max_rows = (config.options.mermaid.mmdc and config.options.mermaid.mmdc.max_rows) or 20
        local dims = graphics.calc_image_cells(cached_png, max_cols, max_rows)
        local rel_png = vim.fn.fnamemodify(cached_png, ":.")

        local dim_label = (dims.px_width and dims.px_height)
          and string.format("󰡷 %s [mmdc · %dx%d]", rel_png, dims.px_width, dims.px_height)
          or ("󰡷 " .. rel_png .. " [mmdc]")
        virt_lines = { { { "  " .. dim_label, "SuperMarkdownMermaidReady" } } }
        for _ = 1, dims.rows do
          table.insert(virt_lines, { { "", "None" } })
        end

        if not preview_pane_open then
          graphics.register_placement(bufnr, {
            png_path = cached_png,
            anchor_lnum = block.end_lnum,
            row_offset = 2, -- 1 line after closing fence + 1 line for PNG header badge
            col_offset = 2,
            cols = dims.cols,
            rows = dims.rows,
          })
          has_mmdc_placements = true
        end
      else
        local prev_err = mmdc.get_error and mmdc.get_error(code, mmdc_opts) or nil
        if prev_err then
          virt_lines = {
            { { "  󰀦 " .. prev_err, "DiagnosticError" } },
          }
        else
          virt_lines = {
            { { "  󰡷 Rendering Mermaid PNG to .mmdc/ via mmdc...", "SuperMarkdownMermaidReady" } },
          }
          mmdc.compile(code, mmdc_opts, function(err, res)
            if not vim.api.nvim_buf_is_valid(bufnr) then
              return
            end
            if M.get_active_renderer() == "mmdc" then
              M.render_status(bufnr)
            end
          end)
        end
      end
    else
      virt_lines = diagram_cache[cache_key]
      if not virt_lines then
        local rendered_ok = false
        local async_pending = false
        if active_renderer == "termaid" then
          local t_opts = vim.tbl_deep_extend("force", config.options.mermaid.termaid or {}, opts.termaid or {})
          local t_cached = termaid.get_cached and termaid.get_cached(code, t_opts) or nil
          if t_cached and t_cached.virt_lines and #t_cached.virt_lines > 0 then
            virt_lines = t_cached.virt_lines
            rendered_ok = true
          elseif #vim.api.nvim_list_uis() > 0 and not opts.sync and termaid.render_async then
            -- Interactive UI: never freeze editing for up to 3.5s; render instant pure-Lua ASCII placeholder
            -- and swap in styled termaid output asynchronously once ready.
            async_pending = true
            termaid.render_async(code, t_opts, function(ok, t_res)
              if ok and t_res and t_res.virt_lines and #t_res.virt_lines > 0 then
                diagram_cache[cache_key] = t_res.virt_lines
                if vim.api.nvim_buf_is_valid(bufnr) and M.get_active_renderer() == "termaid" then
                  M.render_inline(bufnr, ns_id, opts)
                end
              end
            end)
          else
            local ok, t_res = termaid.render(code, t_opts)
            if ok and t_res and t_res.virt_lines and #t_res.virt_lines > 0 then
              virt_lines = t_res.virt_lines
              rendered_ok = true
            end
          end
        end

        if not rendered_ok then
          local ascii_lines = ascii.render(code)
          virt_lines = {}
          for idx, l in ipairs(ascii_lines) do
            if idx == 1 then
              table.insert(virt_lines, { { l, "SuperMarkdownMermaidReady" } })
            elseif ascii.tokenize_line then
              table.insert(virt_lines, ascii.tokenize_line(l))
            else
              table.insert(virt_lines, { { l, "SuperMarkdownTableBorder" } })
            end
          end
        end
        if not async_pending then
          diagram_cache[cache_key] = virt_lines
        end
      end
    end

    -- 1. Attach live rendered diagram as virt_lines right beneath the block
    -- (When the side Live Preview Pane is open, it renders the diagram on the right,
    --  so we omit duplicate virt_lines in the editable buffer for smooth scrolling)
    -- Use priority 85 (below codeblock bottom border priority 90) so the codeblock's
    -- ╰────╯ border closes the code fence before the diagram box begins, and use a
    -- deterministic extmark id per block so it can never stack duplicates.
    if not preview_pane_open and virt_lines then
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, block.end_lnum - 1, 0, {
        id = 900000 + b_idx * 2,
        virt_lines = virt_lines,
        virt_lines_above = false,
        priority = 85,
      })
    end

    -- 2. Add single unified header banner on the opening ```mermaid fence
    -- (deterministic extmark id prevents stacking)
    local open_line = vim.api.nvim_buf_get_lines(bufnr, block.start_lnum - 1, block.start_lnum, false)[1] or ""
    local indent = open_line:match("^(%s*)") or ""
    local filler = string.rep("─", math.max(4, 60 - 38 - #indent))
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, block.start_lnum - 1, 0, {
      id = 900000 + b_idx * 2 + 1,
      end_col = #open_line,
      conceal = "",
      virt_text = {
        { indent .. "╭─ ", "SuperMarkdownCodeBorder" },
        { "󰡷 mermaid [Live In-Buffer Render]", "SuperMarkdownMermaidReady" },
        { " " .. filler .. "╮", "SuperMarkdownCodeBorder" },
      },
      virt_text_pos = "inline",
      priority = 95,
    })

    -- 3. Optionally conceal raw code if conceal_code is enabled
    if opts.conceal_code and block.end_lnum - block.start_lnum > 1 then
      for c_line = block.start_lnum, block.end_lnum - 2 do
        local l_text = vim.api.nvim_buf_get_lines(bufnr, c_line, c_line + 1, false)[1] or ""
        pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, c_line, 0, {
          end_col = #l_text,
          conceal = "",
          priority = 90,
        })
      end
    else
      -- 4. Syntax highlight the raw mermaid code block lines
      if opts.syntax ~= false and block.end_lnum - block.start_lnum > 1 then
        syntax.highlight_block(bufnr, ns_id, block.start_lnum, block.end_lnum - 2)
      end
    end
  end

  if has_mmdc_placements then
    vim.schedule(function()
      if M.get_active_renderer() ~= "mmdc" then
        return
      end
      if preview.is_open and preview.is_open() then
        return
      end
      if vim.api.nvim_buf_is_valid(bufnr) then
        local winid = vim.fn.bufwinid(bufnr)
        if winid ~= -1 and vim.api.nvim_win_is_valid(winid) then
          graphics.sync_window(winid)
        end
      end
    end)
  end
end

function M.render_status(bufnr)
  local ok_r, r_mod = pcall(require, "super-markdown.render")
  if ok_r and r_mod.is_enabled(bufnr) then
    r_mod.render(bufnr, true)
  else
    M.render_inline(bufnr, NS_ID)
  end
end

return M
