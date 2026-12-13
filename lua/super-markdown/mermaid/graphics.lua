local config = require("super-markdown.config")

local M = {}

-- Active placements tracked per buffer: bufnr -> { [id] = placement }
local placements_by_buf = {}
-- Currently rendered image IDs on screen per window: winid -> { [id] = { bufnr, protocol, png_path, row, col, cols, rows } }
local active_win_images = {}
-- Cached PNG metadata & base64 chunks: png_path -> { mtime_key, size, b64, chunks, px_w, px_h }
local png_cache = {}
local next_image_id = 40000
local autocmd_group = nil

--- Clear cached PNG bytes/base64/dimensions
function M.clear_png_cache()
  png_cache = {}
end

--- Load and cache PNG bytes, base64 chunks, and dimensions keyed by file mtime + size
local function get_cached_png_data(png_path)
  if not png_path or png_path == "" then
    return nil
  end
  local stat = vim.uv.fs_stat(png_path)
  if not stat or not stat.size or stat.size <= 0 then
    png_cache[png_path] = nil
    return nil
  end
  local mtime_key = string.format("%d:%d:%d", stat.mtime and stat.mtime.sec or 0, stat.mtime and stat.mtime.nsec or 0, stat.size)
  local cached = png_cache[png_path]
  if cached and cached.mtime_key == mtime_key then
    return cached
  end

  local f = io.open(png_path, "rb")
  if not f then
    return nil
  end
  local png_bytes = f:read("*a")
  f:close()
  if not png_bytes or #png_bytes < 24 then
    return nil
  end

  local px_w, px_h = nil, nil
  if png_bytes:sub(1, 8) == "\137PNG\r\n\26\n" then
    local b1, b2, b3, b4 = png_bytes:byte(17, 20)
    local b5, b6, b7, b8 = png_bytes:byte(21, 24)
    local w = ((b1 * 256 + b2) * 256 + b3) * 256 + b4
    local h = ((b5 * 256 + b6) * 256 + b7) * 256 + b8
    if w > 0 and h > 0 then
      px_w, px_h = w, h
    end
  end

  local b64 = vim.base64.encode(png_bytes)
  local b64_chunks = {}
  local chunk_size = 4096
  local total_len = #b64
  local pos = 1
  while pos <= total_len do
    table.insert(b64_chunks, b64:sub(pos, pos + chunk_size - 1))
    pos = pos + chunk_size
  end

  cached = {
    mtime_key = mtime_key,
    size = #png_bytes,
    b64 = b64,
    chunks = b64_chunks,
    px_w = px_w,
    px_h = px_h,
  }
  png_cache[png_path] = cached
  return cached
end

--- Detect whether the active terminal supports native inline graphics
--- Supports WezTerm, Ghostty / libghostty, and Kitty.
--- @param env table|nil optional env table (defaults to vim.env) for testing
--- @return string|nil terminal_type ("wezterm" | "ghostty" | "kitty" | nil)
function M.detect_terminal(env)
  env = env or vim.env
  local term_program = type(env.TERM_PROGRAM) == "string" and env.TERM_PROGRAM:lower() or ""
  local term = type(env.TERM) == "string" and env.TERM:lower() or ""

  -- WezTerm (native Linux/macOS/Windows/WSL)
  if env.WEZTERM_EXECUTABLE ~= nil
    or env.WEZTERM_PANE ~= nil
    or env.WEZTERM_UNIX_SOCKET ~= nil
    or env.WEZTERM_CONFIG_FILE ~= nil
    or env.WEZTERM_CONFIG_DIR ~= nil
    or term_program:find("wezterm", 1, true) ~= nil
    or term:find("wezterm", 1, true) ~= nil then
    return "wezterm"
  end

  -- Ghostty & libghostty-based terminals (Ghostty, cmux, embedded libghostty)
  if env.GHOSTTY_RESOURCES_DIR ~= nil
    or env.GHOSTTY_BIN_DIR ~= nil
    or env.GHOSTTY_SHELL_FEATURES ~= nil
    or env.LIBGHOSTTY ~= nil
    or term_program:find("ghostty", 1, true) ~= nil
    or term:find("ghostty", 1, true) ~= nil then
    return "ghostty"
  end

  -- Kitty
  if env.KITTY_PID ~= nil
    or env.KITTY_WINDOW_ID ~= nil
    or term:find("kitty", 1, true) ~= nil then
    return "kitty"
  end

  return nil
end

--- Check whether inline PNG graphics rendering is supported in the current terminal
--- @param env table|nil optional env table
--- @param allowed_terminals string[]|nil optional allowlist (defaults to config)
--- @return boolean supported, string|nil term_type
function M.is_supported(env, allowed_terminals)
  local term_type = M.detect_terminal(env)
  if not term_type then
    return false, nil
  end
  local allowed = allowed_terminals
    or (config.options.mermaid and config.options.mermaid.mmdc and config.options.mermaid.mmdc.terminals)
    or { "wezterm", "ghostty", "kitty" }
  for _, t in ipairs(allowed) do
    if t == term_type then
      return true, term_type
    end
  end
  return false, term_type
end

--- Select the graphics protocol for a given terminal type
--- @param term_type string|nil
--- @param pref string|nil ("auto" | "kitty" | "iterm2")
--- @return string protocol ("kitty" | "iterm2")
function M.select_protocol(term_type, pref)
  pref = pref or (config.options.mermaid and config.options.mermaid.mmdc and config.options.mermaid.mmdc.protocol) or "auto"
  if pref == "kitty" or pref == "iterm2" then
    return pref
  end
  -- Ghostty / libghostty, Kitty, and modern WezTerm all support the Kitty Graphics Protocol
  -- (which provides clean image ID deletion via a=d).
  if term_type == "wezterm" or term_type == "ghostty" or term_type == "kitty" then
    return "kitty"
  end
  return "kitty"
end

local png_dim_cache = {} -- png_path -> { mtime_key, w, h }
local has_sent_kitty_graphics = false

--- Read width and height in pixels from a PNG file's IHDR header (pure Lua, zero dependencies, mtime-cached)
--- @param png_path string
--- @return number|nil width, number|nil height
function M.read_png_dimensions(png_path)
  if not png_path or png_path == "" then
    return nil, nil
  end
  local mtime_key = nil
  local stat = vim.uv.fs_stat(png_path)
  if stat and stat.size and stat.size >= 24 then
    mtime_key = string.format("%d:%d:%d", stat.mtime and stat.mtime.sec or 0, stat.mtime and stat.mtime.nsec or 0, stat.size)
    local cached = png_cache[png_path]
    if cached and cached.mtime_key == mtime_key then
      return cached.px_w, cached.px_h
    end
    local dcached = png_dim_cache[png_path]
    if dcached and dcached.mtime_key == mtime_key then
      return dcached.w, dcached.h
    end
  end
  local f = io.open(png_path, "rb")
  if not f then
    return nil, nil
  end
  local header = f:read(24)
  f:close()
  if not header or #header < 24 then
    return nil, nil
  end
  -- Verify PNG magic bytes: 89 50 4E 47 0D 0A 1A 0A
  if header:sub(1, 8) ~= "\137PNG\r\n\26\n" then
    return nil, nil
  end
  local b1, b2, b3, b4 = header:byte(17, 20)
  local b5, b6, b7, b8 = header:byte(21, 24)
  local width = ((b1 * 256 + b2) * 256 + b3) * 256 + b4
  local height = ((b5 * 256 + b6) * 256 + b7) * 256 + b8
  if width <= 0 or height <= 0 then
    return nil, nil
  end
  if mtime_key then
    png_dim_cache[png_path] = { mtime_key = mtime_key, w = width, h = height }
  end
  return width, height
end

--- Calculate terminal cell dimensions (cols, rows) preserving the PNG's aspect ratio
--- @param png_path string
--- @param max_cols number|nil
--- @param max_rows number|nil
--- @return table { cols = number, rows = number, px_width = number|nil, px_height = number|nil }
function M.calc_image_cells(png_path, max_cols, max_rows)
  local mmdc_opts = (config.options.mermaid and config.options.mermaid.mmdc) or {}
  local cap_cols = max_cols or mmdc_opts.max_cols or 72
  local cap_rows = max_rows or mmdc_opts.max_rows or 20
  cap_cols = math.max(16, math.floor(cap_cols))
  cap_rows = math.max(6, math.floor(cap_rows))

  local px_w, px_h = M.read_png_dimensions(png_path)
  if not px_w or not px_h then
    return {
      cols = math.min(cap_cols, 60),
      rows = math.min(cap_rows, 14),
      px_width = nil,
      px_height = nil,
    }
  end

  -- Typical monospace terminal cell ratio is ~1:2 (width:height in pixels)
  -- Assume HiDPI PNG (~2x scale), so ~18px per col and ~36px per row
  local scale = tonumber(mmdc_opts.scale) or 3
  local px_per_col = 9 * scale
  local px_per_row = 18 * scale

  local desired_cols = px_w / px_per_col
  local desired_rows = px_h / px_per_row

  -- Fit within cap_cols x cap_rows while preserving aspect ratio
  local fit_ratio = math.min(1, cap_cols / math.max(1, desired_cols), cap_rows / math.max(1, desired_rows))
  local cols = math.max(10, math.floor(desired_cols * fit_ratio + 0.5))
  local rows = math.max(4, math.floor(desired_rows * fit_ratio + 0.5))

  return {
    cols = math.min(cap_cols, cols),
    rows = math.min(cap_rows, rows),
    px_width = px_w,
    px_height = px_h,
  }
end

--- Wrap an escape sequence for tmux passthrough when running inside tmux
--- @param seq string
--- @param env table|nil
--- @return string
function M.wrap_tmux(seq, env)
  env = env or vim.env
  if env.TMUX and env.TMUX ~= "" then
    return "\027Ptmux;" .. seq:gsub("\027", "\027\027") .. "\027\\"
  end
  return seq
end

--- Build Kitty Graphics Protocol transmit + place escape sequence (Ghostty / libghostty / Kitty / WezTerm)
--- Uses chunked direct base64 transmission (t=d, f=100) with C=1 (no cursor move) and q=2 (quiet).
--- @param png_bytes string raw PNG bytes
--- @param opts table { id = number, row = number, col = number, cols = number, rows = number }
--- @return string seq
function M.build_kitty_sequence(png_bytes, opts)
  local b64 = vim.base64.encode(png_bytes)
  local id = opts.id or 1
  local row = math.max(1, math.floor(opts.row or 1))
  local col = math.max(1, math.floor(opts.col or 1))
  local cols = math.max(1, math.floor(opts.cols or 40))
  local rows = math.max(1, math.floor(opts.rows or 12))

  local chunks = {}
  -- Save cursor, move to (row, col)
  table.insert(chunks, string.format("\027[s\027[%d;%dH", row, col))

  local chunk_size = 4096
  local total_len = #b64
  local pos = 1
  local first = true
  while pos <= total_len do
    local part = b64:sub(pos, pos + chunk_size - 1)
    pos = pos + chunk_size
    local more = (pos <= total_len) and 1 or 0
    if first then
      table.insert(
        chunks,
        string.format("\027_Ga=T,f=100,t=d,i=%d,c=%d,r=%d,C=1,q=2,m=%d;%s\027\\", id, cols, rows, more, part)
      )
      first = false
    else
      table.insert(chunks, string.format("\027_Gm=%d,q=2;%s\027\\", more, part))
    end
  end

  -- Restore cursor
  table.insert(chunks, "\027[u")
  return table.concat(chunks)
end

--- Build Kitty Graphics Protocol delete escape sequence
--- @param id number|nil image ID to delete (nil deletes all images)
--- @return string seq
function M.build_kitty_delete(id)
  if id then
    return string.format("\027_Ga=d,d=I,i=%d,q=2\027\\", id)
  end
  return "\027_Ga=d,d=A,q=2\027\\"
end

--- Build iTerm2 OSC 1337 inline image escape sequence (WezTerm alternative)
--- @param png_bytes string raw PNG bytes
--- @param opts table { row = number, col = number, cols = number, rows = number }
--- @return string seq
function M.build_iterm2_sequence(png_bytes, opts)
  local b64 = vim.base64.encode(png_bytes)
  local row = math.max(1, math.floor(opts.row or 1))
  local col = math.max(1, math.floor(opts.col or 1))
  local cols = math.max(1, math.floor(opts.cols or 40))
  local rows = math.max(1, math.floor(opts.rows or 12))
  return string.format(
    "\027[s\027[%d;%dH\027]1337;File=inline=1;size=%d;width=%d;height=%d;preserveAspectRatio=1:%s\007\027[u",
    row,
    col,
    #png_bytes,
    cols,
    rows,
    b64
  )
end

--- Write raw escape sequence to the terminal UI (no-op in headless mode)
--- @param seq string
--- @return boolean sent
function M.write_tty(seq)
  if not seq or seq == "" then
    return false
  end
  if #vim.api.nvim_list_uis() == 0 then
    return false
  end
  local wrapped = M.wrap_tmux(seq)
  if vim.api.nvim_ui_send then
    local ok = pcall(vim.api.nvim_ui_send, wrapped)
    if ok then
      return true
    end
  end
  local tty_path = (vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1) and "CONOUT$" or "/dev/tty"
  local tty = io.open(tty_path, "wb")
  if tty then
    tty:write(wrapped)
    tty:flush()
    tty:close()
    return true
  end
  return false
end

function M.has_active()
  return has_sent_kitty_graphics or next(placements_by_buf) ~= nil or next(active_win_images) ~= nil
end

--- Ensure lifecycle autocmds are installed for re-syncing and cleaning up inline images
local function ensure_autocmds()
  if autocmd_group then
    return
  end
  autocmd_group = vim.api.nvim_create_augroup("SuperMarkdownMermaidGraphics", { clear = true })

  vim.api.nvim_create_autocmd({ "WinEnter", "BufEnter" }, {
    group = autocmd_group,
    callback = function()
      if next(placements_by_buf) == nil and next(active_win_images) == nil then
        return
      end
      local winid = vim.api.nvim_get_current_win()
      vim.schedule(function()
        if vim.api.nvim_win_is_valid(winid) then
          M.sync_window(winid)
        end
      end)
    end,
  })

  vim.api.nvim_create_autocmd({ "WinScrolled", "WinResized", "VimResized" }, {
    group = autocmd_group,
    callback = function()
      if next(placements_by_buf) == nil and next(active_win_images) == nil then
        return
      end
      vim.schedule(function()
        M.sync_all_windows()
      end)
    end,
  })

  vim.api.nvim_create_autocmd({ "BufLeave", "BufHidden", "TabLeave" }, {
    group = autocmd_group,
    callback = function(ev)
      if next(placements_by_buf) == nil and next(active_win_images) == nil then
        return
      end
      local winid = vim.api.nvim_get_current_win()
      M.clear_window(winid)
      if ev.event == "BufHidden" then
        M.clear_buffer(ev.buf)
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "BufWipeout", "BufDelete" }, {
    group = autocmd_group,
    callback = function(ev)
      if placements_by_buf[ev.buf] or next(active_win_images) ~= nil then
        M.clear_buffer(ev.buf)
      end
    end,
  })

  vim.api.nvim_create_autocmd("WinClosed", {
    group = autocmd_group,
    callback = function(ev)
      local winid = tonumber(ev.match)
      if winid and active_win_images[winid] then
        M.clear_window(winid)
      end
    end,
  })
end

--- Clear currently displayed graphics in a specific window
--- @param winid number
function M.clear_window(winid)
  local active = active_win_images[winid]
  if not active then
    return
  end
  local had_iterm2 = false
  for id, info in pairs(active) do
    if info.protocol == "kitty" then
      M.write_tty(M.build_kitty_delete(id))
    elseif info.protocol == "iterm2" then
      had_iterm2 = true
    end
  end
  active_win_images[winid] = nil
  if had_iterm2 and #vim.api.nvim_list_uis() > 0 then
    pcall(vim.cmd, "redraw!")
  end
end

--- Clear all registered placements and active terminal graphics for a buffer
--- @param bufnr number
function M.clear_buffer(bufnr)
  local had_iterm2 = false
  local entries = placements_by_buf[bufnr]
  if entries then
    for id, entry in pairs(entries) do
      if entry.protocol == "kitty" then
        M.write_tty(M.build_kitty_delete(id))
      elseif entry.protocol == "iterm2" then
        had_iterm2 = true
      end
    end
    placements_by_buf[bufnr] = nil
  end
  -- Also prune from any window showing those IDs
  for _, active in pairs(active_win_images) do
    for id, info in pairs(active) do
      if info.bufnr == bufnr then
        if info.protocol == "kitty" then
          M.write_tty(M.build_kitty_delete(id))
        elseif info.protocol == "iterm2" then
          had_iterm2 = true
        end
        active[id] = nil
      end
    end
  end
  if had_iterm2 and #vim.api.nvim_list_uis() > 0 then
    pcall(vim.cmd, "redraw!")
  end
end

--- Clear all terminal graphics across all buffers and windows
--- @param force? boolean Force emitting terminal-wide Kitty delete even if no placements were tracked
function M.clear_all(force)
  local had_any = has_sent_kitty_graphics or next(placements_by_buf) ~= nil or next(active_win_images) ~= nil
  for winid, _ in pairs(active_win_images) do
    M.clear_window(winid)
  end
  placements_by_buf = {}
  active_win_images = {}
  if not force and not had_any then
    return
  end
  has_sent_kitty_graphics = false
  local supported, term_type = M.is_supported()
  if supported and M.select_protocol(term_type) == "kitty" then
    M.write_tty(M.build_kitty_delete(nil))
  end
end

--- Register an inline PNG placement for a buffer
--- @param bufnr number
--- @param placement table { png_path, anchor_lnum, row_offset, col_offset, cols, rows }
--- @return number id
function M.register_placement(bufnr, placement)
  has_sent_kitty_graphics = true
  ensure_autocmds()
  next_image_id = next_image_id + 1
  if next_image_id > 60000 then
    next_image_id = 40001
  end
  local id = next_image_id
  local _, term_type = M.is_supported()
  local protocol = M.select_protocol(term_type)

  placements_by_buf[bufnr] = placements_by_buf[bufnr] or {}
  placements_by_buf[bufnr][id] = {
    id = id,
    bufnr = bufnr,
    png_path = placement.png_path,
    anchor_lnum = placement.anchor_lnum,
    row_offset = placement.row_offset or 1,
    col_offset = placement.col_offset or 2,
    cols = placement.cols or 40,
    rows = placement.rows or 12,
    src_x = placement.src_x,
    src_y = placement.src_y,
    src_w = placement.src_w,
    src_h = placement.src_h,
    protocol = protocol,
  }
  return id
end

--- Get registered placements for a buffer (useful for diagnostics and tests)
--- @param bufnr number
--- @return table
function M.get_placements(bufnr)
  return placements_by_buf[bufnr] or {}
end

--- Build Kitty sequence from pre-chunked base64 data (with optional source-rectangle crop for zoom/pan)
local function build_kitty_sequence_from_chunks(b64_chunks, opts)
  local id = opts.id or 1
  local row = math.max(1, math.floor(opts.row or 1))
  local col = math.max(1, math.floor(opts.col or 1))
  local cols = math.max(1, math.floor(opts.cols or 40))
  local rows = math.max(1, math.floor(opts.rows or 12))

  local crop_params = ""
  if opts.src_w and opts.src_h and opts.src_w > 0 and opts.src_h > 0 then
    crop_params = string.format(
      ",x=%d,y=%d,w=%d,h=%d",
      math.max(0, math.floor(opts.src_x or 0)),
      math.max(0, math.floor(opts.src_y or 0)),
      math.max(1, math.floor(opts.src_w)),
      math.max(1, math.floor(opts.src_h))
    )
  end

  local chunks = { string.format("\027[s\027[%d;%dH", row, col) }
  local n = #b64_chunks
  for i, part in ipairs(b64_chunks) do
    local more = (i < n) and 1 or 0
    if i == 1 then
      table.insert(
        chunks,
        string.format("\027_Ga=T,f=100,t=d,i=%d,c=%d,r=%d%s,C=1,q=2,m=%d;%s\027\\", id, cols, rows, crop_params, more, part)
      )
    else
      table.insert(chunks, string.format("\027_Gm=%d,q=2;%s\027\\", more, part))
    end
  end
  table.insert(chunks, "\027[u")
  return table.concat(chunks)
end

--- Synchronize and draw visible inline PNG placements for a window
--- Skips redraw when visible placements are identical to what is already rendered.
--- @param winid number|nil
function M.sync_window(winid)
  winid = winid or vim.api.nvim_get_current_win()
  if not vim.api.nvim_win_is_valid(winid) then
    M.clear_window(winid)
    return
  end

  local bufnr = vim.api.nvim_win_get_buf(winid)
  local entries = placements_by_buf[bufnr]
  if not entries or vim.tbl_isempty(entries) then
    M.clear_window(winid)
    return
  end

  -- Do not draw background inline images underneath an open floating Mermaid preview window
  local mp = package.loaded["super-markdown.mermaid.preview"]
  if mp and mp.is_open and mp.is_open() and mp.get_window and mp.get_window() ~= winid then
    M.clear_window(winid)
    return
  end

  if #vim.api.nvim_list_uis() == 0 then
    return
  end

  local supported = M.is_supported()
  if not supported then
    M.clear_window(winid)
    return
  end

  local win_pos = vim.api.nvim_win_get_position(winid) -- 0-indexed { row, col }
  local win_top = win_pos[1] + 1 -- 1-indexed screen row
  local win_left = win_pos[2] + 1 -- 1-indexed screen col
  local win_h = vim.api.nvim_win_get_height(winid)
  local win_w = vim.api.nvim_win_get_width(winid)
  local win_bottom = win_top + win_h - 1
  local win_right = win_left + win_w - 1

  -- Compute desired visible placements first
  local desired = {}
  for id, entry in pairs(entries) do
    local sp = vim.fn.screenpos(winid, entry.anchor_lnum, 1)
    if sp and sp.row and sp.row > 0 then
      local img_row = sp.row + (entry.row_offset or 1)
      local img_col = math.max(win_left, (sp.col or win_left) + (entry.col_offset or 0))
      if img_row >= win_top and (img_row + entry.rows - 1) <= win_bottom and img_col < win_right then
        local avail_cols = math.max(1, win_right - img_col)
        local draw_cols = math.min(entry.cols, avail_cols)
        desired[id] = {
          bufnr = bufnr,
          protocol = entry.protocol,
          png_path = entry.png_path,
          row = img_row,
          col = img_col,
          cols = draw_cols,
          rows = entry.rows,
          src_x = entry.src_x,
          src_y = entry.src_y,
          src_w = entry.src_w,
          src_h = entry.src_h,
        }
      end
    end
  end

  local function same_placement(a, b)
    return a and b
      and a.png_path == b.png_path
      and a.row == b.row
      and a.col == b.col
      and a.cols == b.cols
      and a.rows == b.rows
      and a.protocol == b.protocol
      and a.src_x == b.src_x
      and a.src_y == b.src_y
      and a.src_w == b.src_w
      and a.src_h == b.src_h
  end

  -- Fast-path: if every currently rendered image matches desired state, skip TTY writes completely
  local prev = active_win_images[winid] or {}
  local unchanged = true
  for id, info in pairs(prev) do
    if not same_placement(desired[id], info) then
      unchanged = false
      break
    end
  end
  if unchanged then
    for id, _ in pairs(desired) do
      if not prev[id] then
        unchanged = false
        break
      end
    end
  end
  if unchanged then
    return
  end

  -- Delete only images that scrolled off-screen or changed position/size/crop
  local next_active = {}
  for id, info in pairs(prev) do
    if same_placement(desired[id], info) then
      next_active[id] = info
    elseif info.protocol == "kitty" then
      M.write_tty(M.build_kitty_delete(id))
    end
  end

  -- Transmit only new or moved images using cached base64 chunks
  for id, d in pairs(desired) do
    if not next_active[id] then
      local cached = get_cached_png_data(d.png_path)
      if cached and cached.b64 and #cached.b64 > 0 then
        local seq
        if d.protocol == "iterm2" then
          seq = string.format(
            "\027[s\027[%d;%dH\027]1337;File=inline=1;size=%d;width=%d;height=%d;preserveAspectRatio=1:%s\007\027[u",
            d.row,
            d.col,
            cached.size,
            d.cols,
            d.rows,
            cached.b64
          )
        else
          seq = build_kitty_sequence_from_chunks(cached.chunks, {
            id = id,
            row = d.row,
            col = d.col,
            cols = d.cols,
            rows = d.rows,
            src_x = d.src_x,
            src_y = d.src_y,
            src_w = d.src_w,
            src_h = d.src_h,
          })
        end
        if M.write_tty(seq) then
          next_active[id] = d
        end
      end
    end
  end

  active_win_images[winid] = next_active
end

--- Sync all visible windows in the current tabpage
function M.sync_all_windows()
  for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(winid) then
      local bufnr = vim.api.nvim_win_get_buf(winid)
      if placements_by_buf[bufnr] and not vim.tbl_isempty(placements_by_buf[bufnr]) then
        M.sync_window(winid)
      elseif active_win_images[winid] then
        M.clear_window(winid)
      end
    end
  end
end

return M
