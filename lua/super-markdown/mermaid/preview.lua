local config = require("super-markdown.config")
local compiler = require("super-markdown.mermaid.compiler")
local syntax = require("super-markdown.mermaid.syntax")
local termaid = require("super-markdown.mermaid.termaid")
local mmdc = require("super-markdown.mermaid.mmdc")
local graphics = require("super-markdown.mermaid.graphics")
local ascii_mod = require("super-markdown.mermaid.ascii")

local M = {}

local preview_win = nil
local preview_buf = nil
local active_src_bufnr = nil
local NS_ID = vim.api.nvim_create_namespace("super_markdown_mermaid_popup")
local ascii_cache = {} -- key (renderer:width:hash) -> render result

function M.is_open()
  return preview_win ~= nil and vim.api.nvim_win_is_valid(preview_win)
end

function M.get_window()
  return M.is_open() and preview_win or nil
end

local function is_wsl()
  return vim.fn.has("wsl") == 1 or vim.env.WSL_DISTRO_NAME ~= nil or vim.env.WSL_INTEROP ~= nil
end

--- Detect whether the active terminal supports native inline graphics (WezTerm Windows/WSL, Ghostty/libghostty, Kitty)
--- @return string|nil terminal_type ("wezterm" | "ghostty" | "kitty" | nil)
function M.detect_graphics_terminal()
  return graphics.detect_terminal()
end

--- Build the image display command for the detected graphics terminal (supports WezTerm Windows & WSL, Kitty, Ghostty)
--- @param png_path string
--- @param width number
--- @param height number
--- @param term_type? string
--- @return string[]|nil cmd
function M.build_image_cmd(png_path, width, height, term_type)
  term_type = term_type or M.detect_graphics_terminal()
  local w = math.max(20, width - 4)
  local h = math.max(10, height - 4)

  if term_type == "wezterm" then
    local wez_bin = nil
    for _, candidate in ipairs({ "wezterm", "wezterm.exe" }) do
      if vim.fn.executable(candidate) == 1 then
        wez_bin = candidate
        break
      end
    end
    if wez_bin then
      local target = png_path
      if is_wsl() and wez_bin:match("%.exe$") and vim.fn.executable("wslpath") == 1 then
        local win_path = vim.fn.system({ "wslpath", "-w", png_path }):gsub("%s+$", "")
        if vim.v.shell_error == 0 and win_path ~= "" then
          target = win_path
        end
      end
      return {
        wez_bin,
        "imgcat",
        "--width", tostring(w),
        "--height", tostring(h),
        "--position", "0,0",
        target,
      }
    end
  end

  if term_type == "kitty" and vim.fn.executable("kitty") == 1 then
    local place_arg = string.format("%dx%d@0x0", w, h)
    return {
      "kitty",
      "+kitten",
      "icat",
      "--transfer-mode=stream",
      "--place=" .. place_arg,
      "--align=center",
      png_path,
    }
  end

  -- Universal fallback for WezTerm (WSL without wezterm.exe in PATH) or Ghostty via Python/shell OSC 1337 or Kitty APC
  if term_type == "wezterm" or term_type == "ghostty" or term_type == "kitty" then
    if vim.fn.executable("python3") == 1 then
      local py_script
      if term_type == "wezterm" then
        -- WezTerm natively renders iTerm2 OSC 1337 inline images (works seamlessly across WSL/Windows)
        py_script = string.format(
          "import base64,sys; d=open(sys.argv[1],'rb').read(); b=base64.b64encode(d).decode(); sys.stdout.write(f'\\033]1337;File=inline=1;size={len(d)};width=%d;height=%d;preserveAspectRatio=1:{b}\\007'); sys.stdout.flush()",
          w, h
        )
      else
        -- Kitty Graphics Protocol (Kitty / Ghostty)
        py_script = string.format(
          "import base64,sys; d=base64.b64encode(open(sys.argv[1],'rb').read()).decode(); cs=[d[i:i+4096] for i in range(0,len(d),4096)]; [sys.stdout.write(f'\\033_G'+(f'a=T,f=100,c=%d,r=%d,' if i==0 else '')+f'm={1 if i<len(cs)-1 else 0};{c}\\033\\\\') for i,c in enumerate(cs)]; sys.stdout.flush()",
          w, h
        )
      end
      return { "python3", "-c", py_script, png_path }
    end
  end

  return nil
end

function M.close()
  local prev_src_buf = active_src_bufnr
  if preview_win and vim.api.nvim_win_is_valid(preview_win) then
    graphics.clear_window(preview_win)
    pcall(vim.api.nvim_win_close, preview_win, true)
  end
  if preview_buf and vim.api.nvim_buf_is_valid(preview_buf) then
    graphics.clear_buffer(preview_buf)
  end
  preview_win = nil
  preview_buf = nil
  active_src_bufnr = nil

  local ok_mmd, mermaid_init = pcall(require, "super-markdown.mermaid")
  local active_r = (ok_mmd and mermaid_init.get_active_renderer and mermaid_init.get_active_renderer()) or "internal"
  if active_r ~= "mmdc" then
    graphics.clear_all()
  end

  vim.schedule(function()
    if M.is_open() then
      return
    end
    local cur_r = (ok_mmd and mermaid_init.get_active_renderer and mermaid_init.get_active_renderer()) or "internal"
    if cur_r ~= "mmdc" then
      graphics.clear_all()
    end
    if prev_src_buf and vim.api.nvim_buf_is_valid(prev_src_buf) and ok_mmd and mermaid_init.render_status then
      pcall(mermaid_init.render_status, prev_src_buf)
    end
    local pp = package.loaded["super-markdown.preview_pane"]
    if pp and pp.is_open and pp.is_open() then
      pcall(pp.refresh, true)
    end
  end)
end

local function style_ascii_buffer(buf)
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then return end
  vim.api.nvim_buf_clear_namespace(buf, NS_ID, 0, -1)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for idx, line in ipairs(lines) do
    local lnum = idx - 1
    if idx == 1 then
      pcall(vim.api.nvim_buf_set_extmark, buf, NS_ID, lnum, 0, {
        end_col = #line,
        hl_group = "SuperMarkdownMermaidReady",
        priority = 100,
      })
    elseif line:find("▼") or line:find("▶") or line:find("►") or line:find("◀") or line:find("──") or line:find("─►") then
      pcall(vim.api.nvim_buf_set_extmark, buf, NS_ID, lnum, 0, {
        end_col = #line,
        hl_group = "SuperMarkdownMermaidArrow",
        priority = 90,
      })
    elseif line:find("│") and not line:find("┌") and not line:find("└") and not line:find("╭") and not line:find("╰") then
      pcall(vim.api.nvim_buf_set_extmark, buf, NS_ID, lnum, 0, {
        end_col = #line,
        hl_group = "SuperMarkdownMermaidNodeLabel",
        priority = 90,
      })
    else
      pcall(vim.api.nvim_buf_set_extmark, buf, NS_ID, lnum, 0, {
        end_col = #line,
        hl_group = "SuperMarkdownTableBorder",
        priority = 80,
      })
    end
  end
end

--- Open a rendered PNG file in a dedicated Neovim buffer with zoom & pan support
--- @param png_path string
--- @param opts table|nil { split?: "tab" | "vsplit" | "split" }
function M.open_png_in_buffer(png_path, opts)
  opts = opts or {}
  if not png_path or vim.fn.filereadable(png_path) ~= 1 then
    vim.notify("SuperMarkdown: PNG file not found: " .. tostring(png_path), vim.log.levels.WARN)
    return
  end

  local split_mode = opts.split or "tab"
  if split_mode == "vsplit" then
    vim.cmd("vnew")
  elseif split_mode == "split" then
    vim.cmd("new")
  else
    vim.cmd("tabnew")
  end

  local img_win = vim.api.nvim_get_current_win()
  local img_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(img_win, img_buf)

  vim.bo[img_buf].buftype = "nofile"
  vim.bo[img_buf].bufhidden = "wipe"
  vim.bo[img_buf].swapfile = false
  vim.bo[img_buf].filetype = "supermarkdown_png"
  pcall(vim.api.nvim_buf_set_name, img_buf, "mmdc://" .. vim.fn.fnamemodify(png_path, ":t"))
  pcall(vim.api.nvim_set_option_value, "number", false, { win = img_win })
  pcall(vim.api.nvim_set_option_value, "relativenumber", false, { win = img_win })
  pcall(vim.api.nvim_set_option_value, "signcolumn", "no", { win = img_win })
  pcall(vim.api.nvim_set_option_value, "statuscolumn", "", { win = img_win })
  pcall(vim.api.nvim_set_option_value, "wrap", false, { win = img_win })

  local zoom = 1.0
  local pan_x = 0.0
  local pan_y = 0.0

  local function render_png_buf()
    if not (vim.api.nvim_win_is_valid(img_win) and vim.api.nvim_buf_is_valid(img_buf)) then
      return
    end
    graphics.clear_window(img_win)
    graphics.clear_buffer(img_buf)

    local win_w = vim.api.nvim_win_get_width(img_win)
    local win_h = vim.api.nvim_win_get_height(img_win)
    local max_cols = math.max(16, win_w - 4)
    local max_rows = math.max(6, win_h - 4)
    local dims = graphics.calc_image_cells(png_path, max_cols, max_rows)

    local draw_cols = dims.cols
    local draw_rows = dims.rows
    local src_x, src_y, src_w, src_h = nil, nil, nil, nil

    if zoom < 1.0 then
      draw_cols = math.max(10, math.floor(dims.cols * zoom + 0.5))
      draw_rows = math.max(4, math.floor(dims.rows * zoom + 0.5))
    elseif zoom > 1.0 and dims.px_width and dims.px_height then
      draw_cols = max_cols
      draw_rows = max_rows
      src_w = math.max(16, math.floor(dims.px_width / zoom + 0.5))
      src_h = math.max(16, math.floor(dims.px_height / zoom + 0.5))
      src_x = math.floor(pan_x * math.max(0, dims.px_width - src_w) + 0.5)
      src_y = math.floor(pan_y * math.max(0, dims.px_height - src_h) + 0.5)
    end

    local rel_path = vim.fn.fnamemodify(png_path, ":.")
    local header = string.format(
      "  󰋩 %s  (%dx%d · Zoom %d%%)  [+/-] Zoom | [hjkl] Pan | [0] Reset | [o] External | [q] Close",
      rel_path,
      dims.px_width or 0,
      dims.px_height or 0,
      math.floor(zoom * 100 + 0.5)
    )
    local lines = { header }
    for _ = 1, draw_rows + 1 do
      table.insert(lines, "")
    end

    vim.bo[img_buf].modifiable = true
    vim.bo[img_buf].readonly = false
    vim.api.nvim_buf_set_lines(img_buf, 0, -1, false, lines)
    vim.bo[img_buf].modifiable = false
    vim.bo[img_buf].readonly = true

    vim.api.nvim_buf_clear_namespace(img_buf, NS_ID, 0, -1)
    pcall(vim.api.nvim_buf_set_extmark, img_buf, NS_ID, 0, 0, {
      end_col = #header,
      hl_group = "SuperMarkdownMermaidReady",
      priority = 100,
    })

    if graphics.is_supported() then
      local col_offset = math.max(2, math.floor((win_w - draw_cols) / 2))
      graphics.register_placement(img_buf, {
        png_path = png_path,
        anchor_lnum = 1,
        row_offset = 1,
        col_offset = col_offset,
        cols = draw_cols,
        rows = draw_rows,
        src_x = src_x,
        src_y = src_y,
        src_w = src_w,
        src_h = src_h,
      })
      vim.schedule(function()
        if vim.api.nvim_win_is_valid(img_win) then
          graphics.sync_window(img_win)
        end
      end)
    end
  end

  local function bmap(lhs, fn)
    vim.keymap.set("n", lhs, fn, { buffer = img_buf, nowait = true, silent = true })
  end
  local function close_buf()
    graphics.clear_window(img_win)
    graphics.clear_buffer(img_buf)
    if vim.api.nvim_win_is_valid(img_win) then
      pcall(vim.api.nvim_win_close, img_win, true)
    end
  end
  bmap("q", close_buf)
  bmap("<Esc>", close_buf)
  bmap("+", function() zoom = math.min(4.0, zoom + 0.25); render_png_buf() end)
  bmap("=", function() zoom = math.min(4.0, zoom + 0.25); render_png_buf() end)
  bmap("-", function() zoom = math.max(0.5, zoom - 0.25); if zoom <= 1.0 then pan_x, pan_y = 0, 0 end; render_png_buf() end)
  bmap("0", function() zoom = 1.0; pan_x, pan_y = 0.0, 0.0; render_png_buf() end)
  bmap("h", function() pan_x = math.max(0.0, pan_x - 0.15); render_png_buf() end)
  bmap("<Left>", function() pan_x = math.max(0.0, pan_x - 0.15); render_png_buf() end)
  bmap("l", function() pan_x = math.min(1.0, pan_x + 0.15); render_png_buf() end)
  bmap("<Right>", function() pan_x = math.min(1.0, pan_x + 0.15); render_png_buf() end)
  bmap("k", function() pan_y = math.max(0.0, pan_y - 0.15); render_png_buf() end)
  bmap("<Up>", function() pan_y = math.max(0.0, pan_y - 0.15); render_png_buf() end)
  bmap("j", function() pan_y = math.min(1.0, pan_y + 0.15); render_png_buf() end)
  bmap("<Down>", function() pan_y = math.min(1.0, pan_y + 0.15); render_png_buf() end)
  bmap("o", function()
    vim.ui.open(png_path)
    vim.notify("Opened PNG in external viewer: " .. png_path, vim.log.levels.INFO)
  end)

  render_png_buf()
end

--- Extract the corresponding base Mermaid block from checkpoint or git HEAD for Before/After diff (REQ-10)
--- @param src_bufnr number
--- @param diagram_index number|nil
--- @param current_code string
--- @return string|nil base_code, string|nil base_label
function M.extract_base_mermaid_block(src_bufnr, diagram_index, current_code)
  if not (src_bufnr and vim.api.nvim_buf_is_valid(src_bufnr) and diagram_index) then
    return nil, nil
  end
  local ok_df, spec_diff = pcall(require, "super-markdown.spec.diff")
  if not (ok_df and spec_diff and spec_diff.get_base_lines) then
    return nil, nil
  end
  local base_lines, source_label = spec_diff.get_base_lines(src_bufnr)
  if not base_lines or #base_lines == 0 then
    return nil, nil
  end
  local blocks = {}
  local in_block = false
  local code_lines = {}
  for _, line in ipairs(base_lines) do
    if not in_block and line:match("^%s*```mermaid") then
      in_block = true
      code_lines = {}
    elseif in_block and line:match("^%s*```%s*$") then
      in_block = false
      table.insert(blocks, table.concat(code_lines, "\n"))
    elseif in_block then
      table.insert(code_lines, line)
    end
  end
  local base_code = blocks[diagram_index]
  if base_code and base_code ~= (current_code or "") then
    return base_code, source_label or "base"
  end
  return nil, nil
end

function M.open(mermaid_code, open_opts)
  M.close()
  open_opts = open_opts or {}
  local src_bufnr = open_opts.bufnr or vim.api.nvim_get_current_buf()
  local src_win = vim.api.nvim_get_current_win()
  active_src_bufnr = src_bufnr
  if src_win and vim.api.nvim_win_is_valid(src_win) then
    graphics.clear_window(src_win)
  end
  local diagram_index = open_opts.diagram_index
  local base_mermaid_code, base_diff_label = M.extract_base_mermaid_block(src_bufnr, diagram_index, mermaid_code)
  local diff_side = "after" -- "after" (current) | "before" (base/checkpoint)
  local active_code = mermaid_code
  local function get_active_mmdc_opts()
    if diff_side == "before" then
      return { bufnr = src_bufnr } -- hash-named so it never overwrites canonical current diagram PNG
    end
    return { bufnr = src_bufnr, diagram_index = diagram_index }
  end
  local mmdc_opts = get_active_mmdc_opts()

  local p_opts = config.options.mermaid.preview_win or {}
  local width = math.floor(vim.o.columns * (p_opts.width or 0.85))
  local height = math.floor(vim.o.lines * (p_opts.height or 0.85))
  local row = math.floor((vim.o.lines - height) / 2)
  local col = math.floor((vim.o.columns - width) / 2)

  local mermaid_init = require("super-markdown.mermaid")
  local current_renderer = mermaid_init.get_active_renderer()
  local mode = (current_renderer == "mmdc") and "image" or "ascii"
  local latest_result = nil
  local render_seq = 0
  local raster_seq = 0
  local zoom = 1.0
  local pan_x = 0.0
  local pan_y = 0.0

  local function build_title()
    local theme_tag = (current_renderer == "mmdc") and (" · " .. mmdc.get_theme()) or ""
    local vec_tag = (mode == "image" and latest_result and latest_result.svg) and " · SVG" or ""
    local diff_tag = ""
    if base_mermaid_code then
      diff_tag = (diff_side == "before") and (" · BEFORE [" .. tostring(base_diff_label) .. "]") or " · AFTER [modified]"
    end
    return string.format(" 󰡷 Mermaid Diagram Preview (%s%s%s%s · %d%%) ", current_renderer, vec_tag, theme_tag, diff_tag, math.floor(zoom * 100 + 0.5))
  end

  local function build_footer()
    local d_hint = base_mermaid_code and " [D] Before↔After |" or ""
    if width >= 122 then
      return " [+/-] Zoom | [hjkl] Pan | [0] Reset |" .. d_hint .. " [S] Save | [b] Buffer | [t] Renderer | [T] Theme | [a] Img/ASCII | [?] Help | [q] Close "
    elseif width >= 92 then
      return " [+/-] Zoom | [hjkl] Pan |" .. d_hint .. " [S] Save | [b] Buf | [t] Rend | [T] Theme | [?] Help | [q] Close "
    else
      return " [+/-] Zoom |" .. d_hint .. " [S] Save | [b] Buf | [t] Rend | [?] Help | [q] Close "
    end
  end

  local function update_win_chrome()
    if preview_win and vim.api.nvim_win_is_valid(preview_win) then
      pcall(vim.api.nvim_win_set_config, preview_win, {
        title = build_title(),
        title_pos = "center",
        footer = build_footer(),
        footer_pos = "center",
      })
    end
  end

  preview_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[preview_buf].bufhidden = "wipe"
  vim.bo[preview_buf].buftype = "nofile"
  vim.bo[preview_buf].swapfile = false

  preview_win = vim.api.nvim_open_win(preview_buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = row,
    col = col,
    style = "minimal",
    border = p_opts.border or "rounded",
    title = build_title(),
    title_pos = "center",
    footer = build_footer(),
    footer_pos = "center",
  })
  pcall(vim.api.nvim_set_option_value, "wrap", false, { win = preview_win })

  local function get_svg_base_width()
    return math.max(1600, math.floor(width * 18))
  end

  local code_hash = vim.fn.sha256(active_code or "")

  local function render_current_ascii(force)
    local eff_width = math.max(24, math.floor((width - 8) * zoom + 0.5))
    local cache_key = current_renderer .. ":" .. tostring(eff_width) .. ":" .. code_hash
    if not force and ascii_cache[cache_key] then
      return ascii_cache[cache_key]
    end
    local out
    if current_renderer == "termaid" then
      local t_opts = vim.tbl_deep_extend("force", config.options.mermaid.termaid or {}, { max_width = eff_width })
      local ok, t_res = termaid.render(active_code, t_opts)
      if ok and t_res and t_res.text_lines and #t_res.text_lines > 0 then
        out = {
          ascii = t_res.text_lines,
          virt_lines = t_res.virt_lines,
          renderer = "termaid",
        }
      end
    end
    if not out then
      -- Fallback / internal pure-Lua render
      local lines = ascii_mod.render(active_code, { max_width = eff_width })
      out = {
        ascii = lines,
        renderer = "internal",
      }
    end
    ascii_cache[cache_key] = out
    return out
  end

  local function show_status_message(msg, bind_keys_fn)
    if not (preview_win and vim.api.nvim_win_is_valid(preview_win)) then return end
    if not (preview_buf and vim.api.nvim_buf_is_valid(preview_buf)) then return end
    graphics.clear_window(preview_win)
    graphics.clear_buffer(preview_buf)
    vim.bo[preview_buf].modifiable = true
    vim.bo[preview_buf].readonly = false
    vim.api.nvim_buf_set_lines(preview_buf, 0, -1, false, { "", "  " .. msg, "" })
    vim.bo[preview_buf].modifiable = false
    vim.bo[preview_buf].readonly = true
    vim.api.nvim_buf_clear_namespace(preview_buf, NS_ID, 0, -1)
    pcall(vim.api.nvim_buf_set_extmark, preview_buf, NS_ID, 1, 0, {
      end_col = #msg + 2,
      hl_group = "SuperMarkdownMermaidReady",
      priority = 100,
    })
    if bind_keys_fn then bind_keys_fn(preview_buf) end
  end

  local bind_keys

  local function get_view_opts()
    return { zoom = zoom, pan_x = pan_x, pan_y = pan_y }
  end

  local function show_latest_image()
    M._show_image(latest_result, width, height, bind_keys, function()
      mode = "ascii"
      M._show_ascii(render_current_ascii(), bind_keys)
    end, get_view_opts())
  end

  local function rasterize_current_svg(svg_path, my_render_seq)
    raster_seq = raster_seq + 1
    local my_raster_seq = raster_seq
    local target_zoom = zoom
    mmdc.rasterize_svg(svg_path, {
      zoom = target_zoom,
      base_width = get_svg_base_width(),
    }, function(r_err, r_res)
      if my_render_seq ~= render_seq or my_raster_seq ~= raster_seq then
        return
      end
      if not (preview_win and vim.api.nvim_win_is_valid(preview_win)) then
        return
      end
      if not r_err and r_res and r_res.png then
        latest_result = vim.tbl_extend("force", latest_result or {}, {
          svg = svg_path,
          png = r_res.png,
          raster_zoom = target_zoom,
          rasterizer = r_res.rasterizer,
          width = r_res.width,
          height = r_res.height,
        })
        update_win_chrome()
        show_latest_image()
      else
        -- Native SVG rasterizer failed (e.g. diagram still emitted <foreignObject> HTML labels);
        -- disable SVG rasterization for this diagram and fall back to Chromium-rendered PNG.
        if latest_result then
          latest_result.svg = nil
          latest_result.rasterizer = nil
        end
        update_win_chrome()
        if latest_result and latest_result.png and vim.fn.filereadable(latest_result.png) == 1 then
          show_latest_image()
        else
          local cached_png = mmdc.get_cached_png(active_code, mmdc_opts)
          if cached_png then
            latest_result = vim.tbl_extend("force", latest_result or {}, { png = cached_png })
            show_latest_image()
          else
            show_status_message("󰡷 Rendering Mermaid PNG via mmdc...", bind_keys)
            mmdc.compile(active_code, mmdc_opts, function(c_err, c_res)
              if my_render_seq ~= render_seq then return end
              if not (preview_win and vim.api.nvim_win_is_valid(preview_win)) then return end
              if not c_err and c_res and c_res.png then
                latest_result = vim.tbl_extend("force", latest_result or {}, c_res)
                update_win_chrome()
                show_latest_image()
              else
                mode = "ascii"
                latest_result = render_current_ascii()
                M._show_ascii(latest_result, bind_keys)
                vim.notify("SuperMarkdown: " .. tostring(c_err or r_err or "mmdc PNG conversion failed"), vim.log.levels.WARN)
              end
            end)
          end
        end
      end
    end)
  end

  local function render_mmdc_image()
    render_seq = render_seq + 1
    local my_seq = render_seq
    mode = "image"
    update_win_chrome()

    local has_rasterizer = mmdc.detect_rasterizer and mmdc.detect_rasterizer() ~= nil
    if has_rasterizer and mmdc.is_available() then
      local cached_svg = mmdc.get_cached_svg(active_code, mmdc_opts)
      if cached_svg then
        latest_result = vim.tbl_extend("force", latest_result or {}, { svg = cached_svg })
        rasterize_current_svg(cached_svg, my_seq)
        return
      end

      -- Show cached PNG immediately if available while vector SVG compiles in background
      local cached_png = mmdc.get_cached_png(active_code, mmdc_opts)
      if cached_png then
        latest_result = vim.tbl_extend("force", latest_result or {}, { png = cached_png })
        show_latest_image()
      else
        show_status_message("󰡷 Compiling vector SVG via mmdc...", bind_keys)
      end

      mmdc.compile_svg(active_code, mmdc_opts, function(err, res)
        if my_seq ~= render_seq then return end
        if not (preview_win and vim.api.nvim_win_is_valid(preview_win)) then
          return
        end
        if not err and res and res.svg then
          latest_result = vim.tbl_extend("force", latest_result or {}, { svg = res.svg })
          rasterize_current_svg(res.svg, my_seq)
        elseif not cached_png then
          mode = "ascii"
          latest_result = render_current_ascii()
          M._show_ascii(latest_result, bind_keys)
          vim.notify("SuperMarkdown: " .. tostring(err or "mmdc SVG compilation failed"), vim.log.levels.WARN)
        end
      end)
      return
    end

    local cached_png = mmdc.get_cached_png(active_code, mmdc_opts)
    if cached_png then
      latest_result = vim.tbl_extend("force", latest_result or {}, { png = cached_png })
      show_latest_image()
      return
    end

    show_status_message("󰡷 Rendering Mermaid PNG via mmdc...", bind_keys)
    mmdc.compile(active_code, mmdc_opts, function(err, res)
      if my_seq ~= render_seq then return end
      if not (preview_win and vim.api.nvim_win_is_valid(preview_win)) then
        return
      end
      if not err and res and res.png then
        latest_result = vim.tbl_extend("force", latest_result or {}, res)
        show_latest_image()
      else
        mode = "ascii"
        latest_result = render_current_ascii()
        M._show_ascii(latest_result, bind_keys)
        vim.notify("SuperMarkdown: " .. tostring(err or "mmdc PNG conversion failed"), vim.log.levels.WARN)
      end
    end)
  end

  local function refresh_view_transform()
    update_win_chrome()
    if mode == "image" and latest_result and latest_result.png then
      show_latest_image()
      if latest_result.svg and latest_result.raster_zoom ~= zoom and mmdc.detect_rasterizer and mmdc.detect_rasterizer() then
        rasterize_current_svg(latest_result.svg, render_seq)
      end
    elseif mode == "image" and latest_result and latest_result.svg and mmdc.detect_rasterizer and mmdc.detect_rasterizer() then
      rasterize_current_svg(latest_result.svg, render_seq)
    else
      latest_result = render_current_ascii()
      M._show_ascii(latest_result, bind_keys)
    end
  end

  local function pan_view(dx, dy)
    if mode == "image" then
      pan_x = math.max(0.0, math.min(1.0, pan_x + dx * 0.15))
      pan_y = math.max(0.0, math.min(1.0, pan_y + dy * 0.15))
      refresh_view_transform()
    elseif preview_win and vim.api.nvim_win_is_valid(preview_win) then
      pcall(vim.api.nvim_win_call, preview_win, function()
        if dx > 0 then vim.cmd("normal! 6zl")
        elseif dx < 0 then vim.cmd("normal! 6zh") end
        if dy > 0 then vim.cmd("normal! 3j")
        elseif dy < 0 then vim.cmd("normal! 3k") end
      end)
    end
  end

  local function cycle_renderer()
    local avail = mermaid_init.get_available_renderers and mermaid_init.get_available_renderers() or { "internal" }
    if #avail <= 1 then
      vim.notify("SuperMarkdown: Only 'internal' renderer is available. Install 'termaid' or 'mmdc' (in WezTerm/Ghostty/Kitty).", vim.log.levels.WARN)
      return
    end
    local idx = 1
    for i, r in ipairs(avail) do
      if r == current_renderer then
        idx = i
        break
      end
    end
    local next_r = avail[(idx % #avail) + 1]
    current_renderer = next_r
    config.options.mermaid.renderer = next_r
    update_win_chrome()

    if current_renderer == "mmdc" then
      render_mmdc_image()
      if src_bufnr and vim.api.nvim_buf_is_valid(src_bufnr) then
        pcall(mermaid_init.render_status, src_bufnr)
      end
      local pp = package.loaded["super-markdown.preview_pane"]
      if pp and pp.is_open and pp.is_open() then
        pp.refresh(true)
      end
      vim.notify("SuperMarkdown: Switched Mermaid preview to mmdc renderer 󰡷", vim.log.levels.INFO)
    else
      render_seq = render_seq + 1
      mode = "ascii"
      graphics.clear_all()
      latest_result = render_current_ascii()
      M._show_ascii(latest_result, bind_keys)
      if src_bufnr and vim.api.nvim_buf_is_valid(src_bufnr) then
        pcall(mermaid_init.render_status, src_bufnr)
      end
      local pp = package.loaded["super-markdown.preview_pane"]
      if pp and pp.is_open and pp.is_open() then
        pp.refresh(true)
      end
      vim.notify("SuperMarkdown: Switched Mermaid preview to " .. current_renderer .. " renderer 󰡷", vim.log.levels.INFO)
    end
  end

  bind_keys = function(buf)
    if not (buf and vim.api.nvim_buf_is_valid(buf)) then return end
    local set_keymap = function(key, fn)
      vim.keymap.set("n", key, fn, { buffer = buf, nowait = true, silent = true })
    end

    set_keymap("q", M.close)
    set_keymap("Q", M.close)
    set_keymap("<Esc>", M.close)
    set_keymap("?", function()
      require("super-markdown.help").toggle("mermaid")
    end)

    -- Zoom & Pan controls (vector-sharp SVG re-rasterization up to 600% when rasterizer available)
    set_keymap("+", function()
      zoom = math.min(6.0, zoom + 0.25)
      refresh_view_transform()
    end)
    set_keymap("=", function()
      zoom = math.min(6.0, zoom + 0.25)
      refresh_view_transform()
    end)
    set_keymap("-", function()
      zoom = math.max(0.5, zoom - 0.25)
      if zoom <= 1.0 then pan_x, pan_y = 0.0, 0.0 end
      refresh_view_transform()
    end)
    set_keymap("_", function()
      zoom = math.max(0.5, zoom - 0.25)
      if zoom <= 1.0 then pan_x, pan_y = 0.0, 0.0 end
      refresh_view_transform()
    end)
    set_keymap("0", function()
      zoom = 1.0
      pan_x, pan_y = 0.0, 0.0
      refresh_view_transform()
    end)
    set_keymap("h", function() pan_view(-1, 0) end)
    set_keymap("<Left>", function() pan_view(-1, 0) end)
    set_keymap("l", function() pan_view(1, 0) end)
    set_keymap("<Right>", function() pan_view(1, 0) end)
    set_keymap("k", function() pan_view(0, -1) end)
    set_keymap("<Up>", function() pan_view(0, -1) end)
    set_keymap("j", function() pan_view(0, 1) end)
    set_keymap("<Down>", function() pan_view(0, 1) end)

    -- Save current (or zoomed high-resolution) PNG image to project .mmdc/ folder
    set_keymap("S", function()
      local save_opts = vim.tbl_extend("force", mmdc_opts, { zoom = zoom })
      local function do_save(src_png)
        local dest, err, w, h = mmdc.save_high_res_png(src_png, mermaid_code, save_opts)
        if not dest then
          vim.notify("SuperMarkdown: Failed to save PNG — " .. tostring(err), vim.log.levels.WARN)
          return
        end
        local rel = vim.fn.fnamemodify(dest, ":.")
        local dims_str = (w and h) and string.format(" (%dx%d)", w, h) or ""
        vim.notify(string.format("SuperMarkdown: Saved high-res PNG ➔ %s%s 󰆓", rel, dims_str), vim.log.levels.INFO)
      end

      local has_rasterizer = mmdc.detect_rasterizer and mmdc.detect_rasterizer() ~= nil
      if latest_result and latest_result.png and vim.fn.filereadable(latest_result.png) == 1 then
        if not (latest_result.svg and has_rasterizer and latest_result.raster_zoom ~= zoom) then
          do_save(latest_result.png)
          return
        end
      end

      if has_rasterizer and mmdc.is_available() then
        local function raster_and_save(svg_path)
          vim.notify(string.format("SuperMarkdown: Rasterizing %d%% high-res PNG for .mmdc/ ...", math.floor(zoom * 100 + 0.5)), vim.log.levels.INFO)
          mmdc.rasterize_svg(svg_path, {
            zoom = zoom,
            base_width = get_svg_base_width(),
          }, function(r_err, r_res)
            if not r_err and r_res and r_res.png then
              latest_result = vim.tbl_extend("force", latest_result or {}, {
                svg = svg_path,
                png = r_res.png,
                raster_zoom = zoom,
                rasterizer = r_res.rasterizer,
              })
              do_save(r_res.png)
            else
              vim.notify("SuperMarkdown: " .. tostring(r_err or "SVG rasterization failed"), vim.log.levels.WARN)
            end
          end)
        end

        local svg = (latest_result and latest_result.svg and vim.fn.filereadable(latest_result.svg) == 1)
          and latest_result.svg
          or mmdc.get_cached_svg(mermaid_code, mmdc_opts)
        if svg then
          raster_and_save(svg)
        else
          vim.notify("SuperMarkdown: Compiling vector SVG to save high-res PNG...", vim.log.levels.INFO)
          mmdc.compile_svg(mermaid_code, mmdc_opts, function(err, res)
            if not err and res and res.svg then
              raster_and_save(res.svg)
            else
              vim.notify("SuperMarkdown: " .. tostring(err or "mmdc SVG compilation failed"), vim.log.levels.WARN)
            end
          end)
        end
      elseif mmdc.is_available() then
        vim.notify("SuperMarkdown: Rendering PNG to .mmdc/ ...", vim.log.levels.INFO)
        mmdc.compile(mermaid_code, mmdc_opts, function(err, res)
          if not err and res and res.png then
            do_save(res.png)
          else
            vim.notify("SuperMarkdown: " .. tostring(err or "mmdc PNG conversion failed"), vim.log.levels.WARN)
          end
        end)
      else
        vim.notify("SuperMarkdown: 'mmdc' CLI is not installed — cannot save PNG.", vim.log.levels.WARN)
      end
    end)

    -- Open rendered .mmdc/*.png image in a dedicated Neovim buffer
    set_keymap("b", function()
      local open_buf = function(png_path)
        M.close()
        M.open_png_in_buffer(png_path, { split = "tab" })
      end
      local cached_png = (latest_result and latest_result.png and vim.fn.filereadable(latest_result.png) == 1)
        and latest_result.png
        or mmdc.get_cached_png(mermaid_code, mmdc_opts)
      if cached_png then
        open_buf(cached_png)
      elseif mmdc.is_available() then
        vim.notify("SuperMarkdown: Rendering PNG to .mmdc/ for buffer view...", vim.log.levels.INFO)
        mmdc.compile(mermaid_code, mmdc_opts, function(err, res)
          if not err and res and res.png then
            open_buf(res.png)
          else
            vim.notify("SuperMarkdown: " .. tostring(err or "mmdc PNG conversion failed"), vim.log.levels.WARN)
          end
        end)
      else
        vim.notify("SuperMarkdown: 'mmdc' CLI is not installed — cannot generate PNG buffer.", vim.log.levels.WARN)
      end
    end)

    set_keymap("t", cycle_renderer)
    -- REQ-10: Toggle Before ↔ After rendered diagram diff when Mermaid block changed vs base/checkpoint
    set_keymap("D", function()
      if not base_mermaid_code then
        vim.notify("SuperMarkdown: No changes detected for this Mermaid diagram vs base.", vim.log.levels.INFO)
        return
      end
      diff_side = (diff_side == "after") and "before" or "after"
      active_code = (diff_side == "before") and base_mermaid_code or mermaid_code
      mmdc_opts = get_active_mmdc_opts()
      code_hash = vim.fn.sha256(active_code or "")
      latest_result = nil
      update_win_chrome()
      if mode == "image" then
        render_mmdc_image()
      else
        latest_result = render_current_ascii()
        M._show_ascii(latest_result, bind_keys)
      end
      vim.notify(
        "SuperMarkdown Mermaid Diff ➔ " .. (diff_side == "before" and ("BEFORE (" .. tostring(base_diff_label) .. ")") or "AFTER (Current)"),
        vim.log.levels.INFO
      )
    end)
    set_keymap("T", function()
      mmdc.toggle_theme()
      update_win_chrome()
      if mode == "image" or current_renderer == "mmdc" then
        render_mmdc_image()
      end
    end)
    local km = (config.options and config.options.keymaps) or {}
    if km.toggle_mermaid_renderer and km.toggle_mermaid_renderer ~= "" then
      set_keymap(km.toggle_mermaid_renderer, cycle_renderer)
    end

    set_keymap("s", function()
      M.close()
      require("super-markdown.preview_pane").open()
    end)

    set_keymap("w", function()
      M.close()
      require("super-markdown.web_preview").start()
    end)

    set_keymap("v", function()
      M.close()
      require("super-markdown.web_preview").open_in_vscode()
    end)

    set_keymap("a", function()
      render_seq = render_seq + 1
      local my_seq = render_seq
      if mode == "ascii" then
        if not graphics.is_supported() then
          vim.notify("SuperMarkdown: Inline PNG image preview requires Kitty, Ghostty, or WezTerm.", vim.log.levels.WARN)
          return
        end
        mode = "image"
        if latest_result and latest_result.png and vim.fn.filereadable(latest_result.png) == 1 then
          M._show_image(latest_result, width, height, bind_keys, function()
            mode = "ascii"
            M._show_ascii(render_current_ascii(), bind_keys)
          end, get_view_opts())
        elseif mmdc.is_available() then
          render_mmdc_image()
        else
          show_status_message("󰡷 Compiling Mermaid PNG image...", bind_keys)
          compiler.compile(mermaid_code, function(_, result)
            if my_seq ~= render_seq then return end
            if not (preview_win and vim.api.nvim_win_is_valid(preview_win)) then return end
            latest_result = vim.tbl_extend("force", latest_result or {}, result or {})
            if result and result.png then
              M._show_image(latest_result, width, height, bind_keys, function()
                mode = "ascii"
                M._show_ascii(render_current_ascii(), bind_keys)
              end, get_view_opts())
            else
              mode = "ascii"
              M._show_ascii(render_current_ascii(), bind_keys)
              vim.notify("SuperMarkdown: PNG image compilation unavailable", vim.log.levels.WARN)
            end
          end)
        end
      else
        mode = "ascii"
        latest_result = render_current_ascii()
        M._show_ascii(latest_result, bind_keys)
      end
    end)

    set_keymap("o", function()
      local open_target = function(res)
        local target = res and (res.png or res.svg)
        if target and vim.fn.filereadable(target) == 1 then
          vim.ui.open(target)
          vim.notify("Opened diagram in external viewer: " .. target, vim.log.levels.INFO)
        else
          vim.notify("No external image file available (offline or API unreachable)", vim.log.levels.WARN)
        end
      end

      if latest_result and (latest_result.png or latest_result.svg) then
        open_target(latest_result)
      else
        vim.notify("SuperMarkdown: Exporting Mermaid SVG/PNG...", vim.log.levels.INFO)
        compiler.compile(mermaid_code, function(_, result)
          latest_result = vim.tbl_extend("force", latest_result or {}, result or {})
          open_target(latest_result)
        end)
      end
    end)

    set_keymap("r", function()
      for k, _ in pairs(ascii_cache) do
        if k:sub(-#code_hash) == code_hash then
          ascii_cache[k] = nil
        end
      end
      if latest_result then
        if latest_result.png then pcall(os.remove, latest_result.png) end
        if latest_result.svg then pcall(os.remove, latest_result.svg) end
      end
      M.open(mermaid_code, open_opts)
    end)
  end

  local aug = vim.api.nvim_create_augroup("SuperMarkdownMermaidPreviewWin", { clear = true })
  vim.api.nvim_create_autocmd({ "WinEnter", "BufEnter" }, {
    group = aug,
    buffer = preview_buf,
    callback = function()
      if mode == "image" and preview_win and vim.api.nvim_win_is_valid(preview_win) then
        vim.schedule(function()
          if mode == "image" and preview_win and vim.api.nvim_win_is_valid(preview_win) then
            graphics.sync_window(preview_win)
          end
        end)
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = aug,
    pattern = tostring(preview_win),
    once = true,
    callback = function()
      local closed_src = active_src_bufnr
      if preview_win then
        graphics.clear_window(preview_win)
      end
      if preview_buf and vim.api.nvim_buf_is_valid(preview_buf) then
        graphics.clear_buffer(preview_buf)
      end
      preview_win = nil
      preview_buf = nil
      active_src_bufnr = nil
      if mermaid_init.get_active_renderer() ~= "mmdc" then
        graphics.clear_all()
      end
      vim.schedule(function()
        if M.is_open() then return end
        if mermaid_init.get_active_renderer() ~= "mmdc" then
          graphics.clear_all()
        end
        if closed_src and vim.api.nvim_buf_is_valid(closed_src) then
          pcall(mermaid_init.render_status, closed_src)
        end
        local pp = package.loaded["super-markdown.preview_pane"]
        if pp and pp.is_open and pp.is_open() then
          pcall(pp.refresh, true)
        end
      end)
    end,
  })

  if current_renderer == "mmdc" then
    render_mmdc_image()
  else
    latest_result = render_current_ascii()
    M._show_ascii(latest_result, bind_keys)
  end
end

function M._show_ascii(result, bind_keys)
  if not (preview_win and vim.api.nvim_win_is_valid(preview_win)) then return end
  if not (preview_buf and vim.api.nvim_buf_is_valid(preview_buf)) or vim.bo[preview_buf].buftype == "terminal" then
    preview_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[preview_buf].bufhidden = "wipe"
    vim.bo[preview_buf].buftype = "nofile"
    vim.bo[preview_buf].swapfile = false
    vim.api.nvim_win_set_buf(preview_win, preview_buf)
  end

  graphics.clear_window(preview_win)
  graphics.clear_buffer(preview_buf)

  local lines = { "" }
  for _, l in ipairs((result and result.ascii) or { "No ASCII representation available." }) do
    table.insert(lines, "  " .. l)
  end
  table.insert(lines, "")

  vim.bo[preview_buf].modifiable = true
  vim.bo[preview_buf].readonly = false
  vim.api.nvim_buf_set_lines(preview_buf, 0, -1, false, lines)
  vim.bo[preview_buf].modifiable = false
  vim.bo[preview_buf].readonly = true

  vim.api.nvim_buf_clear_namespace(preview_buf, NS_ID, 0, -1)
  if result and result.virt_lines and #result.virt_lines > 0 then
    -- Apply exact syntax highlighted extmarks from termaid styled-json
    for r_idx, v_row in ipairs(result.virt_lines) do
      local col = 2 -- account for the leading 2-space margin
      local line_nr = r_idx -- 0-indexed line_nr corresponding to lines[line_nr + 1]
      for _, chunk in ipairs(v_row) do
        local txt = chunk[1] or ""
        local hl = chunk[2] or "None"
        local byte_len = #txt
        if hl ~= "None" and byte_len > 0 then
          pcall(vim.api.nvim_buf_set_extmark, preview_buf, NS_ID, line_nr, col, {
            end_col = col + byte_len,
            hl_group = hl,
            priority = 90,
          })
        end
        col = col + byte_len
      end
    end
  else
    style_ascii_buffer(preview_buf)
  end

  bind_keys(preview_buf)
end

function M._show_image(result, width, height, bind_keys, fallback_fn, view_opts)
  if not (preview_win and vim.api.nvim_win_is_valid(preview_win)) then return end
  local gfx_ok = graphics.is_supported()
  if not (result and result.png and vim.fn.filereadable(result.png) == 1 and gfx_ok) then
    if fallback_fn then fallback_fn() end
    return
  end

  if not (preview_buf and vim.api.nvim_buf_is_valid(preview_buf)) or vim.bo[preview_buf].buftype == "terminal" then
    preview_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[preview_buf].bufhidden = "wipe"
    vim.bo[preview_buf].buftype = "nofile"
    vim.bo[preview_buf].swapfile = false
    vim.api.nvim_win_set_buf(preview_win, preview_buf)
  end

  graphics.clear_window(preview_win)
  graphics.clear_buffer(preview_buf)

  view_opts = view_opts or {}
  local zoom = view_opts.zoom or 1.0
  local pan_x = view_opts.pan_x or 0.0
  local pan_y = view_opts.pan_y or 0.0

  local max_cols = math.max(16, width - 6)
  local max_rows = math.max(6, height - 4)
  local dims = graphics.calc_image_cells(result.png, max_cols, max_rows)

  local draw_cols = dims.cols
  local draw_rows = dims.rows
  local src_x, src_y, src_w, src_h = nil, nil, nil, nil

  if zoom < 1.0 then
    draw_cols = math.max(10, math.floor(dims.cols * zoom + 0.5))
    draw_rows = math.max(4, math.floor(dims.rows * zoom + 0.5))
  elseif zoom > 1.0 and dims.px_width and dims.px_height then
    draw_cols = max_cols
    draw_rows = max_rows
    src_w = math.max(16, math.floor(dims.px_width / zoom + 0.5))
    src_h = math.max(16, math.floor(dims.px_height / zoom + 0.5))
    src_x = math.floor(pan_x * math.max(0, dims.px_width - src_w) + 0.5)
    src_y = math.floor(pan_y * math.max(0, dims.px_height - src_h) + 0.5)
  end

  local display_path = vim.fn.fnamemodify(result.svg or result.png, ":.")
  local engine_tag = (result.svg and result.rasterizer) and ("SVG→" .. result.rasterizer .. " · ") or ""
  local dim_label = (dims.px_width and dims.px_height)
    and string.format("  󰡷 %s  [%s%dx%d · %d%%]", display_path, engine_tag, dims.px_width, dims.px_height, math.floor(zoom * 100 + 0.5))
    or string.format("  󰡷 %s  [%s%d%%]", display_path, engine_tag, math.floor(zoom * 100 + 0.5))

  local lines = { dim_label }
  for _ = 1, draw_rows + 1 do
    table.insert(lines, "")
  end

  vim.bo[preview_buf].modifiable = true
  vim.bo[preview_buf].readonly = false
  vim.api.nvim_buf_set_lines(preview_buf, 0, -1, false, lines)
  vim.bo[preview_buf].modifiable = false
  vim.bo[preview_buf].readonly = true

  vim.api.nvim_buf_clear_namespace(preview_buf, NS_ID, 0, -1)
  pcall(vim.api.nvim_buf_set_extmark, preview_buf, NS_ID, 0, 0, {
    end_col = #dim_label,
    hl_group = "SuperMarkdownMermaidReady",
    priority = 100,
  })

  local col_offset = math.max(2, math.floor((width - draw_cols) / 2))
  graphics.register_placement(preview_buf, {
    png_path = result.png,
    anchor_lnum = 1,
    row_offset = 1,
    col_offset = col_offset,
    cols = draw_cols,
    rows = draw_rows,
    src_x = src_x,
    src_y = src_y,
    src_w = src_w,
    src_h = src_h,
  })

  bind_keys(preview_buf)

  local target_win = preview_win
  vim.schedule(function()
    if target_win and vim.api.nvim_win_is_valid(target_win) then
      graphics.sync_window(target_win)
    end
  end)
end

return M
