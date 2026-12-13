local config = require("super-markdown.config")
local toc = require("super-markdown.toc")

local M = {}

local active_floats = {} -- target_win -> { float_win, float_buf, stacked, lines_key, win_w, height, border_h, row }
local augroup_id = nil
local is_updating = false
local NS_ID = vim.api.nvim_create_namespace("super_markdown_sticky_headers")

--- Truncate a UTF-8 string cleanly so its display width fits within `max_w` screen cells
--- @param str string
--- @param max_w number
--- @return string
local function truncate_to_width(str, max_w)
  if max_w <= 0 then
    return ""
  end
  if vim.fn.strdisplaywidth(str) <= max_w then
    return str
  end
  local ellipsis = "…"
  local ell_w = vim.fn.strdisplaywidth(ellipsis)
  if max_w <= ell_w then
    return vim.fn.strcharpart(str, 0, max_w)
  end
  local target_w = max_w - ell_w
  local lo, hi = 0, vim.fn.strcharlen(str)
  while lo < hi do
    local mid = math.floor((lo + hi + 1) / 2)
    local sub = vim.fn.strcharpart(str, 0, mid)
    if vim.fn.strdisplaywidth(sub) <= target_w then
      lo = mid
    else
      hi = mid - 1
    end
  end
  return vim.fn.strcharpart(str, 0, lo) .. ellipsis
end

--- Check whether a window is a non-floating window displaying an eligible markdown/preview buffer
--- @param win number
--- @return boolean
local function is_eligible_win(win)
  if not win or not vim.api.nvim_win_is_valid(win) then
    return false
  end
  local cfg = vim.api.nvim_win_get_config(win)
  if cfg and (cfg.relative or "") ~= "" then
    return false
  end
  local buf = vim.api.nvim_win_get_buf(win)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return false
  end
  local ft = vim.bo[buf].filetype
  local s_opts = (config.options and config.options.sticky) or {}
  if ft == "supermarkdown_preview" then
    return s_opts.preview_win ~= false
  end
  if ft == "markdown" or ft == "md" or ft == "markdown.mdx" then
    return s_opts.source_win ~= false
  end
  return false
end

--- Close any orphaned `supermarkdown_sticky` floating windows not tracked in `active_floats`
local function cleanup_orphan_floats()
  local tracked = {}
  for _, data in pairs(active_floats) do
    if data and data.float_win then
      tracked[data.float_win] = true
    end
  end
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(w) and not tracked[w] then
      local cfg = vim.api.nvim_win_get_config(w)
      if cfg and (cfg.relative or "") ~= "" then
        local b = vim.api.nvim_win_get_buf(w)
        if b and vim.api.nvim_buf_is_valid(b) and vim.bo[b].filetype == "supermarkdown_sticky" then
          pcall(vim.api.nvim_win_close, w, true)
          if vim.api.nvim_buf_is_valid(b) then
            pcall(vim.api.nvim_buf_delete, b, { force = true })
          end
        end
      end
    end
  end
end

--- Check if sticky stacked headers are enabled
--- @return boolean
function M.is_enabled()
  local s_opts = (config.options and config.options.sticky) or {}
  return s_opts.enabled == true
end

--- Enable sticky stacked headers
function M.enable()
  config.options.sticky = config.options.sticky or {}
  config.options.sticky.enabled = true
  M.setup_autocmds()
  M.update_all()
  vim.notify("SuperMarkdown: Sticky Stacked Headers Enabled 󰄵", vim.log.levels.INFO)
end

--- Disable sticky stacked headers
function M.disable()
  config.options.sticky = config.options.sticky or {}
  config.options.sticky.enabled = false
  M.close_all()
  vim.notify("SuperMarkdown: Sticky Stacked Headers Disabled 󰄱", vim.log.levels.INFO)
end

--- Toggle sticky stacked headers (or switch mode: "last" | "stack" | "on" | "off")
--- @param arg? string
function M.toggle(arg)
  if type(arg) == "string" and arg ~= "" then
    local a = arg:lower()
    if a == "last" or a == "stack" then
      M.set_mode(a)
      return
    elseif a == "on" or a == "enable" then
      M.enable()
      return
    elseif a == "off" or a == "disable" then
      M.disable()
      return
    end
  end
  if M.is_enabled() then
    M.disable()
  else
    M.enable()
  end
end

--- Switch sticky header display mode ("last" = show only last header, "stack" = ancestor chain ending in last header)
--- @param mode string "last"|"stack"
function M.set_mode(mode)
  mode = (mode == "last") and "last" or "stack"
  config.options.sticky = config.options.sticky or {}
  config.options.sticky.mode = mode
  config.options.sticky.enabled = true
  M.setup_autocmds()
  M.update_all()
  vim.notify("SuperMarkdown: Sticky Header Mode ➔ " .. mode .. " 󰄵", vim.log.levels.INFO)
end

--- Return current sticky header mode ("stack" | "last")
--- @return string
function M.get_mode()
  local s_opts = (config.options and config.options.sticky) or {}
  return (s_opts.mode == "last") and "last" or "stack"
end

--- Calculate stacked ancestor headings for a window, always preserving the last active header
--- @param win number Target window ID
--- @return table list of stacked heading items
function M.get_stacked_headers(win)
  if not is_eligible_win(win) then return {} end
  local target_buf = vim.api.nvim_win_get_buf(win)

  local ft = vim.bo[target_buf].filetype
  local is_preview = (ft == "supermarkdown_preview")
  local s_buf = target_buf

  local ok_pp, pp = pcall(require, "super-markdown.preview_pane")
  if is_preview then
    if ok_pp and pp.get_source_buf then
      s_buf = pp.get_source_buf()
    end
  end

  if not s_buf or not vim.api.nvim_buf_is_valid(s_buf) then return {} end
  local headings = toc.get_headings(s_buf)
  if #headings == 0 then return {} end

  local win_view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
  local topline = win_view.topline or 1
  local cur_lnum = vim.api.nvim_win_get_cursor(win)[1]

  -- Helper to map a source heading line into target window coordinates
  local function heading_win_lnum(h)
    if is_preview and ok_pp then
      local p_lnum = pp.map_source_to_preview(h.lnum)
      return (p_lnum and p_lnum > 0) and p_lnum or nil
    end
    return h.lnum
  end

  -- Helper to build ancestor chain ending at the last heading matching predicate
  local function build_chain_up_to(max_win_lnum, strict)
    local last_idx = nil
    for i = #headings, 1, -1 do
      local wl = heading_win_lnum(headings[i])
      if wl and ((strict and wl < max_win_lnum) or (not strict and wl <= max_win_lnum)) then
        last_idx = i
        break
      end
    end
    if not last_idx then return {} end

    local chain = {}
    local cur_level = 99
    for i = last_idx, 1, -1 do
      local h = headings[i]
      if h.level < cur_level then
        table.insert(chain, 1, h)
        cur_level = h.level
        if cur_level == 1 then break end
      end
    end
    return chain
  end

  -- 1. Primary: build ancestor chain from the LAST heading strictly above viewport top (`topline`)
  --    This guarantees the last scrolled-past header is always shown and never dropped when cursor moves lower.
  local stacked = build_chain_up_to(topline, true)

  -- 2. Fallback when cursor is inside a section below a visible heading (e.g. topline == 1, cursor at L15):
  --    Show the last active header strictly above cursor so enabling sticky header immediately displays context,
  --    while still cleanly hiding when cursor is on line 1 / top heading.
  if #stacked == 0 and cur_lnum > 1 then
    stacked = build_chain_up_to(cur_lnum, true)
  end

  if #stacked == 0 then
    return {}
  end

  -- 3. Enforce mode ("last" vs "stack") and max_depth, ALWAYS keeping the last (deepest) header
  local s_opts = (config.options and config.options.sticky) or {}
  local mode = (s_opts.mode == "last") and "last" or "stack"
  local max_depth = s_opts.max_depth or 3

  if mode == "last" or max_depth <= 1 then
    return { stacked[#stacked] }
  end

  if #stacked > max_depth then
    local trimmed = {}
    table.insert(trimmed, stacked[1])
    local start_idx = math.max(2, #stacked - (max_depth - 2))
    for i = start_idx, #stacked do
      table.insert(trimmed, stacked[i])
    end
    stacked = trimmed
  end

  return stacked
end

--- Internal implementation for updating sticky stacked header float for a specific window
--- @param win number Window ID
local function update_win_impl(win)
  if not M.is_enabled() or not is_eligible_win(win) then
    M.close_for_win(win)
    return
  end

  local stacked = M.get_stacked_headers(win)
  if #stacked == 0 then
    M.close_for_win(win)
    return
  end

  local win_w = vim.api.nvim_win_get_width(win)
  local win_h = vim.api.nvim_win_get_height(win)
  if win_w < 12 or win_h < 2 then
    M.close_for_win(win)
    return
  end

  local has_winbar = false
  pcall(function()
    local wi = vim.fn.getwininfo(win)[1]
    has_winbar = (vim.wo[win].winbar ~= "") or (wi ~= nil and wi.winbar == 1)
  end)
  local row = has_winbar and 1 or 0

  -- Clamp sticky height + border strictly inside the target window's height,
  -- leaving at least 1 content row visible below the sticky header.
  local show_border = (config.options and config.options.sticky and config.options.sticky.show_border ~= false)
  local border_h = show_border and 1 or 0
  local max_content_h = win_h - 1 - border_h
  if max_content_h < 1 and show_border and win_h >= 2 then
    show_border = false
    border_h = 0
    max_content_h = win_h - 1
  end
  if max_content_h < 1 then
    M.close_for_win(win)
    return
  end
  if #stacked > max_content_h then
    local trimmed = {}
    for i = #stacked - max_content_h + 1, #stacked do
      table.insert(trimmed, stacked[i])
    end
    stacked = trimmed
  end

  -- Build formatted display lines truncated strictly to target window width
  local max_line_w = math.max(1, win_w - 1)
  local lines = {}
  for idx, h in ipairs(stacked) do
    local indent = string.rep("  ", idx - 1)
    local is_last = (idx == #stacked)
    local marker = is_last and "▸ " or ""
    local line_str = string.format(" %s%s%s%s", indent, marker, h.icon or "󰲡 ", h.title or "")
    if h.badge and h.badge ~= "" then
      line_str = line_str .. h.badge
    end
    table.insert(lines, truncate_to_width(line_str, max_line_w))
  end

  local height = #lines
  local border = show_border and { "", "", "", "", "", "─", "", "" } or "none"

  local float_data = active_floats[win]
  local fwin = float_data and float_data.float_win
  local fbuf = float_data and float_data.float_buf
  local lines_key = table.concat(lines, "\n")

  if
    float_data
    and fwin
    and vim.api.nvim_win_is_valid(fwin)
    and fbuf
    and vim.api.nvim_buf_is_valid(fbuf)
    and float_data.lines_key == lines_key
    and float_data.win_w == win_w
    and float_data.height == height
    and float_data.border_h == border_h
    and float_data.row == row
    and vim.api.nvim_win_get_width(fwin) == win_w
    and vim.api.nvim_win_get_height(fwin) == height
  then
    float_data.stacked = stacked
    return
  end

  if not (fbuf and vim.api.nvim_buf_is_valid(fbuf)) then
    fbuf = vim.api.nvim_create_buf(false, true)
    vim.bo[fbuf].buftype = "nofile"
    vim.bo[fbuf].bufhidden = "wipe"
    vim.bo[fbuf].swapfile = false
    vim.bo[fbuf].filetype = "supermarkdown_sticky"

    -- Bind interactive jump once when buffer is created
    vim.keymap.set("n", "<CR>", function()
      local cur_row = vim.api.nvim_win_get_cursor(0)[1]
      local cur_data = active_floats[win]
      local item = cur_data and cur_data.stacked and cur_data.stacked[cur_row]
      if item and win and vim.api.nvim_win_is_valid(win) then
        pcall(vim.api.nvim_win_set_cursor, win, { item.lnum, 0 })
        pcall(vim.api.nvim_win_call, win, function()
          local is_top = (config.options and config.options.toc and config.options.toc.sidebar and config.options.toc.sidebar.scroll_to_top) ~= false
          vim.cmd(is_top and "normal! zvzt" or "normal! zvzz")
        end)
        pcall(vim.api.nvim_set_current_win, win)
      end
    end, { buffer = fbuf, silent = true, noremap = true })

    vim.keymap.set({ "n", "v" }, "<LeftMouse>", function()
      local mouse = vim.fn.getmousepos()
      if mouse and mouse.line >= 1 then
        local cur_data = active_floats[win]
        local item = cur_data and cur_data.stacked and cur_data.stacked[mouse.line]
        if item and win and vim.api.nvim_win_is_valid(win) then
          pcall(vim.api.nvim_win_set_cursor, win, { item.lnum, 0 })
          pcall(vim.api.nvim_win_call, win, function()
            local is_top = (config.options and config.options.toc and config.options.toc.sidebar and config.options.toc.sidebar.scroll_to_top) ~= false
            vim.cmd(is_top and "normal! zvzt" or "normal! zvzz")
          end)
          pcall(vim.api.nvim_set_current_win, win)
        end
      end
    end, { buffer = fbuf, silent = true, noremap = true })
  end

  vim.bo[fbuf].modifiable = true
  vim.api.nvim_buf_set_lines(fbuf, 0, -1, false, lines)
  vim.bo[fbuf].modifiable = false

  -- Styling highlights
  pcall(vim.api.nvim_buf_clear_namespace, fbuf, NS_ID, 0, -1)
  for idx, h in ipairs(stacked) do
    local line_nr = idx - 1
    local line_len = #(lines[idx] or "")
    local fg_hl = "SuperMarkdownH" .. (h.level or 1)
    local bg_hl = "SuperMarkdownH" .. (h.level or 1) .. "Bg"
    local indent_len = math.min((idx - 1) * 2 + 1, line_len)
    if indent_len < line_len then
      pcall(vim.api.nvim_buf_set_extmark, fbuf, NS_ID, line_nr, indent_len, {
        end_col = line_len,
        hl_group = fg_hl,
        priority = 90,
      })
    end
    if h.level <= 2 or idx == #stacked then
      pcall(vim.api.nvim_buf_set_extmark, fbuf, NS_ID, line_nr, 0, {
        line_hl_group = bg_hl,
        priority = 80,
      })
    end
  end

  local win_config = {
    relative = "win",
    win = win,
    row = row,
    col = 0,
    width = win_w,
    height = height,
    focusable = false,
    border = border,
    zindex = 45,
  }

  if fwin and vim.api.nvim_win_is_valid(fwin) then
    pcall(vim.api.nvim_win_set_config, fwin, win_config)
  else
    local open_config = vim.tbl_extend("force", win_config, { style = "minimal", noautocmd = true })
    local ok, nw = pcall(vim.api.nvim_open_win, fbuf, false, open_config)
    if ok and nw and vim.api.nvim_win_is_valid(nw) then
      fwin = nw
      pcall(vim.api.nvim_set_option_value, "winhighlight", "Normal:NormalFloat,FloatBorder:SuperMarkdownDivider", { win = fwin })
    end
  end

  if fwin and vim.api.nvim_win_is_valid(fwin) then
    pcall(vim.api.nvim_set_option_value, "wrap", false, { win = fwin })
    pcall(vim.api.nvim_set_option_value, "linebreak", false, { win = fwin })
    pcall(vim.api.nvim_set_option_value, "list", false, { win = fwin })
    pcall(vim.api.nvim_set_option_value, "cursorline", false, { win = fwin })
    pcall(vim.api.nvim_set_option_value, "foldenable", false, { win = fwin })
    pcall(vim.api.nvim_set_option_value, "conceallevel", 0, { win = fwin })
    pcall(vim.api.nvim_set_option_value, "scrolloff", 0, { win = fwin })
    pcall(vim.api.nvim_set_option_value, "sidescrolloff", 0, { win = fwin })
  end

  active_floats[win] = {
    float_win = fwin,
    float_buf = fbuf,
    stacked = stacked,
    lines_key = lines_key,
    win_w = win_w,
    height = height,
    border_h = border_h,
    row = row,
  }
end

--- Update sticky stacked header float for a specific window
--- @param win number Window ID
function M.update_win(win)
  if is_updating then
    return
  end
  is_updating = true
  pcall(update_win_impl, win)
  is_updating = false
end

--- Close sticky header float for a specific window
--- @param win number
function M.close_for_win(win)
  local data = active_floats[win]
  if data then
    if data.float_win and vim.api.nvim_win_is_valid(data.float_win) then
      pcall(vim.api.nvim_win_close, data.float_win, true)
    end
    if data.float_buf and vim.api.nvim_buf_is_valid(data.float_buf) then
      pcall(vim.api.nvim_buf_delete, data.float_buf, { force = true })
    end
    active_floats[win] = nil
  end
end

--- Close all sticky header floats
function M.close_all()
  for w, _ in pairs(active_floats) do
    M.close_for_win(w)
  end
  active_floats = {}
  cleanup_orphan_floats()
end

--- Update sticky header floats across all visible markdown and preview windows
function M.update_all()
  if is_updating then
    return
  end
  if not M.is_enabled() then
    M.close_all()
    return
  end

  is_updating = true
  pcall(function()
    -- Close floats for windows that are no longer valid or no longer showing markdown/preview
    local to_close = {}
    for w, _ in pairs(active_floats) do
      if not is_eligible_win(w) then
        table.insert(to_close, w)
      end
    end
    for _, w in ipairs(to_close) do
      M.close_for_win(w)
    end

    -- Update all eligible windows
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if is_eligible_win(win) then
        update_win_impl(win)
      end
    end

    cleanup_orphan_floats()
  end)
  is_updating = false
end

--- Setup global autocommands for tracking window scroll, resize, and cursor movement
function M.setup_autocmds()
  if augroup_id then
    pcall(vim.api.nvim_del_augroup_by_id, augroup_id)
    augroup_id = nil
  end
  if not M.is_enabled() then
    return
  end

  local last_cursor_sig = {} -- win -> "buf:lnum:topline:tick"
  augroup_id = vim.api.nvim_create_augroup("SuperMarkdownStickyHeaders", { clear = true })
  vim.api.nvim_create_autocmd({ "CursorMoved" }, {
    group = augroup_id,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if not is_eligible_win(win) then
        if active_floats[win] then
          M.close_for_win(win)
        end
        last_cursor_sig[win] = nil
        return
      end
      local buf = vim.api.nvim_win_get_buf(win)
      local lnum = vim.api.nvim_win_get_cursor(win)[1]
      local topline = vim.fn.line("w0")
      local tick = vim.api.nvim_buf_get_changedtick(buf)
      local sig = string.format("%d:%d:%d:%d", buf, lnum, topline, tick)
      if last_cursor_sig[win] == sig then
        return
      end
      last_cursor_sig[win] = sig
      M.update_win(win)
    end,
  })
  vim.api.nvim_create_autocmd({ "WinScrolled" }, {
    group = augroup_id,
    callback = function()
      local updated_any = false
      if type(vim.v.event) == "table" then
        for k, _ in pairs(vim.v.event) do
          local wid = tonumber(k)
          if wid and vim.api.nvim_win_is_valid(wid) then
            last_cursor_sig[wid] = nil
            if is_eligible_win(wid) or active_floats[wid] then
              M.update_win(wid)
            end
            updated_any = true
          end
        end
      end
      if not updated_any then
        local cur = vim.api.nvim_get_current_win()
        last_cursor_sig[cur] = nil
        if is_eligible_win(cur) or active_floats[cur] then
          M.update_win(cur)
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "BufWinEnter", "BufEnter", "WinEnter", "FileType", "WinResized", "VimResized", "TabEnter" }, {
    group = augroup_id,
    callback = function()
      -- Fast-exit when switching between non-markdown windows with no active sticky floats
      local cur = vim.api.nvim_get_current_win()
      if next(active_floats) == nil and not is_eligible_win(cur) then
        return
      end
      last_cursor_sig = {}
      M.update_all()
    end,
  })
  vim.api.nvim_create_autocmd({ "WinClosed" }, {
    group = augroup_id,
    callback = function(args)
      local win = tonumber(args.match)
      if win then
        last_cursor_sig[win] = nil
        if active_floats[win] then
          M.close_for_win(win)
        end
      end
      if next(active_floats) ~= nil then
        vim.schedule(function()
          if M.is_enabled() then
            M.update_all()
          end
        end)
      end
    end,
  })
end

--- Attach sticky header monitoring to a markdown buffer
--- @param bufnr number
function M.attach(bufnr)
  if M.is_enabled() then
    M.setup_autocmds()
    M.update_all()
  end
end

--- Get currently active float window for a target window (for tests / inspection)
--- @param win number
--- @return number|nil
function M.get_float_win(win)
  local data = active_floats[win]
  return (data and data.float_win and vim.api.nvim_win_is_valid(data.float_win)) and data.float_win or nil
end

return M
