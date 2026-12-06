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
local NS_ID = vim.api.nvim_create_namespace("super_markdown_mermaid_popup")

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
  if preview_win and vim.api.nvim_win_is_valid(preview_win) then
    pcall(vim.api.nvim_win_close, preview_win, true)
  end
  preview_win = nil
  preview_buf = nil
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

function M.open(mermaid_code)
  M.close()

  local p_opts = config.options.mermaid.preview_win or {}
  local width = math.floor(vim.o.columns * (p_opts.width or 0.85))
  local height = math.floor(vim.o.lines * (p_opts.height or 0.85))
  local row = math.floor((vim.o.lines - height) / 2)
  local col = math.floor((vim.o.columns - width) / 2)

  local mermaid_init = require("super-markdown.mermaid")
  local current_renderer = mermaid_init.get_active_renderer()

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
    title = string.format(" 󰡷 Mermaid Diagram Preview (%s) ", current_renderer),
    title_pos = "center",
    footer = " [q/<Esc>] Close | [a] Image/ASCII | [t] Cycle Renderer | [w] Browser | [v] VS Code | [o] External ",
    footer_pos = "center",
  })

  local mode = "ascii"
  local latest_result = nil

  local function render_current_ascii()
    if current_renderer == "termaid" then
      local t_opts = vim.tbl_deep_extend("force", config.options.mermaid.termaid or {}, { max_width = width - 8 })
      local ok, t_res = termaid.render(mermaid_code, t_opts)
      if ok and t_res and t_res.text_lines and #t_res.text_lines > 0 then
        return {
          ascii = t_res.text_lines,
          virt_lines = t_res.virt_lines,
          renderer = "termaid",
        }
      end
    end
    -- Fallback / internal pure-Lua render
    local lines = ascii_mod.render(mermaid_code, { max_width = width - 8 })
    return {
      ascii = lines,
      renderer = "internal",
    }
  end

  local function bind_keys(buf)
    if not (buf and vim.api.nvim_buf_is_valid(buf)) then return end
    local set_keymap = function(key, fn)
      vim.keymap.set("n", key, fn, { buffer = buf, nowait = true, silent = true })
    end

    set_keymap("q", M.close)
    set_keymap("Q", M.close)
    set_keymap("<Esc>", M.close)

    set_keymap("t", function()
      local avail = mermaid_init.get_available_renderers and mermaid_init.get_available_renderers() or { "internal" }
      if #avail <= 1 then
        vim.notify("SuperMarkdown: Only 'internal' renderer is available. Install 'termaid' or 'mmdc' (in WezTerm/Ghostty/libghostty).", vim.log.levels.WARN)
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
      if preview_win and vim.api.nvim_win_is_valid(preview_win) then
        pcall(vim.api.nvim_win_set_config, preview_win, {
          title = string.format(" 󰡷 Mermaid Diagram Preview (%s) ", current_renderer),
          title_pos = "center",
        })
      end
      if current_renderer == "mmdc" then
        mode = "image"
        vim.notify("SuperMarkdown: Rendering Mermaid PNG via mmdc...", vim.log.levels.INFO)
        mmdc.compile(mermaid_code, nil, function(err, res)
          if not (preview_win and vim.api.nvim_win_is_valid(preview_win)) then
            return
          end
          if not err and res and res.png then
            latest_result = vim.tbl_extend("force", latest_result or {}, res)
            M._show_image(latest_result, width, height, bind_keys, function()
              mode = "ascii"
              M._show_ascii(render_current_ascii(), bind_keys)
            end)
          else
            mode = "ascii"
            latest_result = render_current_ascii()
            M._show_ascii(latest_result, bind_keys)
            vim.notify("SuperMarkdown: " .. tostring(err or "mmdc PNG conversion failed"), vim.log.levels.WARN)
          end
        end)
      else
        mode = "ascii"
        latest_result = render_current_ascii()
        M._show_ascii(latest_result, bind_keys)
        vim.notify("SuperMarkdown: Switched Mermaid preview to " .. current_renderer .. " renderer 󰡷", vim.log.levels.INFO)
      end
    end)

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
      if mode == "ascii" then
        mode = "image"
        if latest_result and latest_result.png then
          M._show_image(latest_result, width, height, bind_keys, function()
            mode = "ascii"
            M._show_ascii(latest_result, bind_keys)
          end)
        else
          vim.notify("SuperMarkdown: Compiling PNG image...", vim.log.levels.INFO)
          compiler.compile(mermaid_code, function(_, result)
            latest_result = result or latest_result
            if result and result.png then
              M._show_image(result, width, height, bind_keys, function()
                mode = "ascii"
                M._show_ascii(latest_result, bind_keys)
              end)
            else
              mode = "ascii"
              vim.notify("SuperMarkdown: PNG image compilation unavailable", vim.log.levels.WARN)
            end
          end)
        end
      else
        mode = "ascii"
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
          latest_result = result or latest_result
          open_target(latest_result)
        end)
      end
    end)

    set_keymap("r", function()
      if latest_result then
        if latest_result.png then pcall(os.remove, latest_result.png) end
        if latest_result.svg then pcall(os.remove, latest_result.svg) end
      end
      M.open(mermaid_code)
    end)
  end

  latest_result = render_current_ascii()
  M._show_ascii(latest_result, bind_keys)

  -- Auto-compile crisp PNG when running in a supported graphics terminal (WezTerm Windows/WSL, Kitty, Ghostty)
  local backend = config.options.mermaid.backend or "auto"
  local gfx_term = M.detect_graphics_terminal()
  local want_graphics = (backend == "kitty" or backend == "wezterm" or backend == "graphics" or backend == "auto")
  if want_graphics and gfx_term then
    compiler.compile(mermaid_code, function(_, result)
      if not (preview_win and vim.api.nvim_win_is_valid(preview_win)) then
        return
      end
      latest_result = result or latest_result
      if result and result.png then
        mode = "image"
        M._show_image(result, width, height, bind_keys, function()
          mode = "ascii"
          M._show_ascii(latest_result, bind_keys)
        end)
      end
    end)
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

  local lines = { "" }
  for _, l in ipairs(result.ascii or { "No ASCII representation available." }) do
    table.insert(lines, "  " .. l)
  end
  table.insert(lines, "")

  vim.bo[preview_buf].modifiable = true
  vim.bo[preview_buf].readonly = false
  vim.api.nvim_buf_set_lines(preview_buf, 0, -1, false, lines)
  vim.bo[preview_buf].modifiable = false
  vim.bo[preview_buf].readonly = true

  vim.api.nvim_buf_clear_namespace(preview_buf, NS_ID, 0, -1)
  if result.virt_lines and #result.virt_lines > 0 then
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

function M._show_image(result, width, height, bind_keys, fallback_fn)
  if not (preview_win and vim.api.nvim_win_is_valid(preview_win)) then return end
  local gfx_term = M.detect_graphics_terminal()
  local cmd = (result and result.png and gfx_term) and M.build_image_cmd(result.png, width, height, gfx_term) or nil
  if not cmd then
    if fallback_fn then fallback_fn() end
    return
  end

  -- Create a fresh unmodified buffer for jobstart({ term = true })
  local term_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[term_buf].bufhidden = "wipe"
  vim.api.nvim_win_set_buf(preview_win, term_buf)
  preview_buf = term_buf
  bind_keys(term_buf)

  local ok = pcall(vim.fn.jobstart, cmd, {
    term = true,
    on_exit = function(_, exit_code)
      if exit_code ~= 0 then
        vim.schedule(function()
          if fallback_fn then fallback_fn() end
        end)
      end
    end,
  })
  if not ok and fallback_fn then
    fallback_fn()
  end
end

return M
