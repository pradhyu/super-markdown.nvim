-- Live local HTTP web preview server for super-markdown.nvim
-- Uses Neovim's built-in libuv TCP server (zero external dependencies) to render
-- Markdown + real Mermaid.js SVGs + Spec Review Callouts + optional Git Diff highlights.
local config = require("super-markdown.config")

local M = {}

local server = nil
local server_port = nil
local active_buf = nil
local active_tick = -1
local active_version = 0
local active_cursor_line = 1
local active_total_lines = 1
local term_win = nil
local term_buf = nil
local term_job_id = nil
local current_url = nil
local last_term_opts = nil
local AUGROUP = vim.api.nvim_create_augroup("SuperMarkdownWebPreview", { clear = true })

--- Percent-encode a search query string
local function url_encode(str)
  return (tostring(str):gsub("([^%w%-_%.~])", function(c)
    return string.format("%%%02X", string.byte(c))
  end))
end

--- Normalize user-entered URL or search query into a navigable HTTP(S) URL
--- @param raw string
--- @return string|nil
function M.normalize_url(raw)
  local s = vim.trim(tostring(raw or ""))
  if s == "" then
    return nil
  end
  if s:match("^%a[%w%+%-%.]*://") then
    return s
  end
  if s:match("^localhost") or s:match("^127%.0%.0%.1") or s:match("^%d+%.%d+%.%d+%.%d+") then
    return "http://" .. s
  end
  if not s:find("%s") and s:find("%.") then
    return "https://" .. s
  end
  return "https://duckduckgo.com/?q=" .. url_encode(s)
end

local function update_terminal_winbar()
  if not M.is_terminal_open() then
    return
  end
  local display_url = current_url or M.get_url() or ""
  if #display_url > 48 then
    display_url = display_url:sub(1, 45) .. "..."
  end
  -- Escape '%' for Neovim statusline/winbar formatting
  display_url = display_url:gsub("%%", "%%%%")
  local mode_btn = M.is_only_mode() and " ◫ Split " or " ⤢ Only "
  local wb = table.concat({
    "%#Title# ",
    "%@v:lua.SuperMarkdownWebWinbarUrl@󰖟 ",
    display_url ~= "" and display_url or "Enter URL...",
    " ✎%X",
    "%=",
    "%#TabLine#",
    "%@v:lua.SuperMarkdownWebWinbarHome@ ⌂ Preview %X",
    " ",
    "%@v:lua.SuperMarkdownWebWinbarToggleOnly@",
    mode_btn,
    "%X",
    " ",
    "%#DiagnosticError#",
    "%@v:lua.SuperMarkdownWebWinbarClose@ ✕ Close %X",
    "%#Normal# ",
  })
  pcall(vim.api.nvim_set_option_value, "winbar", wb, { win = term_win })
end

_G.SuperMarkdownWebWinbarUrl = function()
  vim.schedule(function()
    M.prompt_url()
  end)
end

_G.SuperMarkdownWebWinbarHome = function()
  vim.schedule(function()
    M.open_preview_home()
  end)
end

_G.SuperMarkdownWebWinbarToggleOnly = function()
  vim.schedule(function()
    M.toggle_only()
  end)
end

_G.SuperMarkdownWebWinbarClose = function()
  vim.schedule(function()
    M.stop()
  end)
end

--- Detect WSL environment
local function is_wsl()
  if vim.fn.has("wsl") == 1 then return true end
  if vim.env.WSL_DISTRO_NAME or vim.env.WSL_INTEROP then return true end
  return false
end

--- Open a URL in the user's browser (handles Windows, WSL, macOS, Linux)
--- @param url string
function M.open_url(url)
  if vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1 then
    vim.fn.jobstart({ "cmd.exe", "/c", "start", "", url }, { detach = true })
    return true
  elseif is_wsl() then
    if vim.fn.executable("wslview") == 1 then
      vim.fn.jobstart({ "wslview", url }, { detach = true })
      return true
    elseif vim.fn.executable("cmd.exe") == 1 then
      vim.fn.jobstart({ "cmd.exe", "/c", "start", "", url }, { detach = true })
      return true
    end
  end

  if vim.ui and vim.ui.open then
    local ok = pcall(vim.ui.open, url)
    if ok then return true end
  end

  if vim.fn.executable("xdg-open") == 1 then
    vim.fn.jobstart({ "xdg-open", url }, { detach = true })
    return true
  elseif vim.fn.executable("open") == 1 then
    vim.fn.jobstart({ "open", url }, { detach = true })
    return true
  end

  return false
end

--- Open a URL in a chromeless Vellum-style side-by-side app window (right half of screen)
--- Works on Windows (WezTerm), WSL, macOS, and Linux using Edge/Chrome/Brave/Chromium --app mode.
--- @param url string
--- @return boolean launched
function M.open_app_window(url)
  local is_win = (vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1)

  if is_win or is_wsl() then
    -- Use PowerShell to detect screen working area and launch Edge/Chrome/Brave in chromeless --app mode on the right half
    local ps_exe = vim.fn.executable("powershell.exe") == 1 and "powershell.exe"
      or (vim.fn.executable("pwsh.exe") == 1 and "pwsh.exe" or (vim.fn.executable("pwsh") == 1 and "pwsh" or nil))
    if ps_exe then
      local ps_script = string.format([[
Add-Type -AssemblyName System.Windows.Forms
$wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$w = [int]($wa.Width / 2)
$h = [int]$wa.Height
$x = [int]($wa.X + $w)
$y = [int]$wa.Y
$cands = @(
  "$env:ProgramFiles(x86)\Microsoft\Edge\Application\msedge.exe",
  "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
  "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
  "$env:ProgramFiles(x86)\Google\Chrome\Application\chrome.exe",
  "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe",
  "$env:ProgramFiles\BraveSoftware\Brave-Browser\Application\brave.exe",
  "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\Application\brave.exe"
)
$exe = $cands | Where-Object { Test-Path $_ } | Select-Object -First 1
if ($exe) {
  Start-Process $exe -ArgumentList "--app=%s","--new-window","--window-size=$w,$h","--window-position=$x,$y"
} else {
  Start-Process "%s"
}
]], url, url)
      local ok = pcall(vim.fn.jobstart, { ps_exe, "-NoProfile", "-WindowStyle", "Hidden", "-Command", ps_script }, { detach = true })
      if ok then
        return true
      end
    end
  end

  -- Linux / macOS Chromium-based --app mode
  local app_bins = {
    "google-chrome",
    "google-chrome-stable",
    "chromium",
    "chromium-browser",
    "brave",
    "brave-browser",
    "microsoft-edge",
    "microsoft-edge-stable",
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
    "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
  }
  for _, bin in ipairs(app_bins) do
    if vim.fn.executable(bin) == 1 then
      local ok = pcall(vim.fn.jobstart, {
        bin,
        "--app=" .. url,
        "--new-window",
        "--window-size=960,1040",
        "--window-position=960,0",
      }, { detach = true })
      if ok then
        return true
      end
    end
  end

  return M.open_url(url)
end

--- Detect an installed terminal browser suitable for embedding inside a Neovim :terminal split
--- @param preferred? string ("auto" | binary name or path)
--- @return string|nil bin
function M.detect_terminal_browser(preferred)
  local web_cfg = (config.options and config.options.web_preview) or {}
  local pref = preferred or web_cfg.terminal_browser or "auto"

  if pref and pref ~= "" and pref ~= "auto" then
    local expanded = vim.fn.expand(pref)
    if vim.fn.executable(expanded) == 1 then
      return expanded
    end
    return nil
  end

  local candidates = {
    "carbonyl",
    vim.fn.expand("~/.local/bin/carbonyl"),
    vim.fn.expand("~/.local/share/super-markdown/carbonyl/node_modules/.bin/carbonyl"),
  }
  for _, cand in ipairs(candidates) do
    if cand and cand ~= "" and vim.fn.executable(cand) == 1 then
      return cand
    end
  end

  return nil
end

--- Build the command argv to launch the terminal browser inside Neovim
--- @param url string
--- @param opts? table { terminal_browser?: string, terminal_browser_args?: string[] }
--- @return string[]|nil cmd, string|nil bin
function M.build_terminal_browser_cmd(url, opts)
  opts = opts or {}
  local web_cfg = (config.options and config.options.web_preview) or {}
  local bin = M.detect_terminal_browser(opts.terminal_browser)
  if not bin then
    return nil, nil
  end

  local cmd = { bin }
  local extra = opts.terminal_browser_args or web_cfg.terminal_browser_args or {}
  for _, arg in ipairs(extra) do
    table.insert(cmd, arg)
  end
  table.insert(cmd, url)
  return cmd, bin
end

--- Check whether the in-Neovim terminal browser split is currently open
--- @return boolean
function M.is_terminal_open()
  return term_win ~= nil
    and vim.api.nvim_win_is_valid(term_win)
    and term_buf ~= nil
    and vim.api.nvim_buf_is_valid(term_buf)
end

--- Check whether the in-Neovim terminal browser is currently the only normal window in its tab
--- @return boolean
function M.is_only_mode()
  if not M.is_terminal_open() then
    return false
  end
  local tab = vim.api.nvim_win_get_tabpage(term_win)
  local normal_wins = 0
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
    local cfg = vim.api.nvim_win_get_config(w)
    if not cfg.relative or cfg.relative == "" then
      normal_wins = normal_wins + 1
    end
  end
  return normal_wins == 1
end

--- Close the in-Neovim terminal browser split and stop its process
--- If the browser is in only-mode (sole window in the tab), restores the source markdown buffer first.
function M.close_terminal()
  local job = term_job_id
  local win = term_win
  local buf = term_buf
  term_job_id = nil
  term_win = nil
  term_buf = nil

  if job and job > 0 then
    pcall(vim.fn.jobstop, job)
  end
  if win and vim.api.nvim_win_is_valid(win) then
    local tab = vim.api.nvim_win_get_tabpage(win)
    local normal_wins = 0
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
      local cfg = vim.api.nvim_win_get_config(w)
      if not cfg.relative or cfg.relative == "" then
        normal_wins = normal_wins + 1
      end
    end
    if normal_wins <= 1 then
      pcall(vim.api.nvim_set_option_value, "winbar", "", { win = win })
      if active_buf and vim.api.nvim_buf_is_valid(active_buf) then
        pcall(vim.api.nvim_win_set_buf, win, active_buf)
      else
        local fallback = vim.api.nvim_create_buf(true, false)
        pcall(vim.api.nvim_win_set_buf, win, fallback)
      end
    else
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
  local function sync_source_buffer_render()
    if active_buf and vim.api.nvim_buf_is_valid(active_buf) then
      local ok_gfx, gfx = pcall(require, "super-markdown.mermaid.graphics")
      if ok_gfx and gfx and gfx.clear_buffer then
        gfx.clear_buffer(active_buf)
      end
      local ok_r, r_mod = pcall(require, "super-markdown.render")
      if ok_r and r_mod and r_mod.is_enabled and r_mod.is_enabled(active_buf) then
        r_mod.render(active_buf, true)
      end
    end
  end

  if buf and vim.api.nvim_buf_is_valid(buf) then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
  vim.schedule(sync_source_buffer_render)
end

--- Toggle between browser-only (full Neovim window) and side-by-side editor + browser split
--- @param bufnr? number
function M.toggle_only(bufnr)
  if not M.is_terminal_open() then
    return M.start_only(bufnr)
  end

  if M.is_only_mode() then
    -- Restore editable source markdown buffer in a left split
    local web_cfg = (config.options and config.options.web_preview) or {}
    local split_width = web_cfg.split_width or 0.5
    pcall(vim.api.nvim_set_current_win, term_win)
    vim.cmd("topleft vsplit")
    local ed_win = vim.api.nvim_get_current_win()
    if active_buf and vim.api.nvim_buf_is_valid(active_buf) then
      pcall(vim.api.nvim_win_set_buf, ed_win, active_buf)
    end
    local target_w = split_width > 0 and split_width < 1
      and math.max(40, math.floor(vim.o.columns * split_width))
      or math.max(40, math.floor(split_width))
    if term_win and vim.api.nvim_win_is_valid(term_win) then
      pcall(vim.api.nvim_win_set_width, term_win, target_w)
    end
    update_terminal_winbar()
    vim.notify("SuperMarkdown: Restored Editor Split (Side-by-Side Browser)", vim.log.levels.INFO)
  else
    -- Hide all other splits so only the browser fills Neovim
    pcall(vim.api.nvim_set_current_win, term_win)
    pcall(vim.cmd, "silent! only")
    update_terminal_winbar()
    vim.notify("SuperMarkdown: Browser-Only Mode (press 'e' or 'o' to restore editor, 'q' to close)", vim.log.levels.INFO)
  end
end

--- Attach keymaps & cleanup autocmd to an in-Neovim browser terminal buffer
function M._attach_terminal_keymaps(buf)
  vim.keymap.set("n", "q", function()
    M.stop()
  end, { buffer = buf, nowait = true, silent = true, desc = "Kill/Close SuperMarkdown Browser Preview" })

  vim.keymap.set("t", "<C-q>", function()
    vim.cmd("stopinsert")
    M.stop()
  end, { buffer = buf, nowait = true, silent = true, desc = "Kill/Close SuperMarkdown Browser Preview (Terminal Mode)" })

  vim.keymap.set("n", "g", function()
    M.prompt_url()
  end, { buffer = buf, nowait = true, silent = true, desc = "Open Address Bar (Navigate to URL)" })

  vim.keymap.set("n", "<C-l>", function()
    M.prompt_url()
  end, { buffer = buf, nowait = true, silent = true, desc = "Open Address Bar (Navigate to URL)" })

  vim.keymap.set("t", "<C-l>", function()
    vim.cmd("stopinsert")
    M.prompt_url()
  end, { buffer = buf, nowait = true, silent = true, desc = "Open Address Bar (Navigate to URL)" })

  vim.keymap.set("n", "H", function()
    M.open_preview_home()
  end, { buffer = buf, nowait = true, silent = true, desc = "Return to Live Markdown Preview" })

  local km = (config.options and config.options.keymaps) or {}
  if km.web_preview_close and km.web_preview_close ~= "" then
    vim.keymap.set("n", km.web_preview_close, function()
      M.stop()
    end, { buffer = buf, nowait = true, silent = true, desc = "Kill/Close SuperMarkdown Browser Preview" })
  end

  vim.keymap.set("n", "e", function()
    M.toggle_only()
  end, { buffer = buf, nowait = true, silent = true, desc = "Toggle Browser-Only vs Side-by-Side Editor" })

  vim.keymap.set("n", "o", function()
    M.toggle_only()
  end, { buffer = buf, nowait = true, silent = true, desc = "Toggle Browser-Only vs Side-by-Side Editor" })

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = AUGROUP,
    buffer = buf,
    once = true,
    callback = function()
      if term_buf == buf then
        local j = term_job_id
        term_job_id = nil
        term_win = nil
        term_buf = nil
        if j and j > 0 then
          pcall(vim.fn.jobstop, j)
        end
      end
    end,
  })
end

--- Navigate the in-Neovim browser to any URL or search query (opens browser if not running)
--- @param raw_url string
--- @param opts? table
--- @return boolean ok
function M.navigate(raw_url, opts)
  local url = M.normalize_url(raw_url)
  if not url then
    return false
  end
  local merged = vim.tbl_extend("force", last_term_opts or {}, opts or {}, { reload = true, focus = true })
  if M.open_in_terminal(url, merged) then
    return true
  end
  vim.notify(
    "SuperMarkdown: 'carbonyl' not found for in-Neovim browser (install with 'npm i -g carbonyl'). Opening in external browser.",
    vim.log.levels.WARN
  )
  return M.open_url(url)
end

--- Open an interactive Neovim address bar prompt to navigate the in-Neovim browser to any URL
function M.prompt_url()
  vim.ui.input({
    prompt = "🌐 URL or Search: ",
    default = current_url or M.get_url() or "https://",
  }, function(input)
    if input and vim.trim(input) ~= "" then
      M.navigate(input)
    end
  end)
end

--- Return the in-Neovim browser to the live Markdown preview URL
function M.open_preview_home()
  local url = M.get_url()
  if url then
    M.navigate(url)
  else
    M.start_nvim(active_buf)
  end
end

--- Open a URL inside a Neovim :terminal split using Carbonyl (or configured terminal browser)
--- @param url string
--- @param opts? table { split?: string, split_width?: number, focus?: boolean, only?: boolean, terminal_browser?: string, terminal_browser_args?: string[] }
--- @return boolean opened
function M.open_in_terminal(url, opts)
  opts = opts or {}
  local cmd = M.build_terminal_browser_cmd(url, opts)
  if not cmd then
    return false
  end

  local web_cfg = (config.options and config.options.web_preview) or {}
  local split_mode = opts.only and "only" or (opts.split or web_cfg.split or "vsplit")

  -- Reuse existing terminal browser split if already running
  if M.is_terminal_open() then
    if opts.reload and url and url ~= "" then
      -- Navigate in-place inside the existing terminal window by swapping to a fresh buffer
      local win = term_win
      local old_job = term_job_id
      local old_buf = term_buf
      local prev_win = vim.api.nvim_get_current_win()
      local new_buf = vim.api.nvim_create_buf(false, true)
      vim.bo[new_buf].bufhidden = "wipe"
      vim.bo[new_buf].swapfile = false

      term_buf = new_buf
      term_job_id = nil
      current_url = url
      last_term_opts = vim.tbl_extend("force", last_term_opts or {}, opts, { reload = nil })

      pcall(vim.api.nvim_set_current_win, win)
      vim.api.nvim_win_set_buf(win, new_buf)

      if old_job and old_job > 0 then
        pcall(vim.fn.jobstop, old_job)
      end
      if old_buf and vim.api.nvim_buf_is_valid(old_buf) then
        pcall(vim.api.nvim_buf_delete, old_buf, { force = true })
      end

      local term_opts = {
        on_exit = function()
          vim.schedule(function()
            if term_buf == new_buf then
              M.close_terminal()
            end
          end)
        end,
      }
      local ok_term, job_id
      if vim.fn.has("nvim-0.11") == 1 then
        term_opts.term = true
        ok_term, job_id = pcall(vim.fn.jobstart, cmd, term_opts)
      else
        ok_term, job_id = pcall(vim.fn.termopen, cmd, term_opts)
      end
      if not ok_term or not job_id or job_id <= 0 then
        M.close_terminal()
        return false
      end
      term_job_id = job_id
      M._attach_terminal_keymaps(new_buf)
      update_terminal_winbar()
      if not opts.focus and prev_win and prev_win ~= win and vim.api.nvim_win_is_valid(prev_win) then
        pcall(vim.api.nvim_set_current_win, prev_win)
      end
      return true
    end

    if split_mode == "only" and not M.is_only_mode() then
      pcall(vim.api.nvim_set_current_win, term_win)
      pcall(vim.cmd, "silent! only")
      update_terminal_winbar()
    elseif opts.focus or split_mode == "only" then
      pcall(vim.api.nvim_set_current_win, term_win)
    end
    return true
  end

  -- Clean up any stale buffer/job handles before opening a fresh split
  M.close_terminal()

  local split_width = opts.split_width or web_cfg.split_width or 0.5
  local source_win = vim.api.nvim_get_current_win()

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false

  local win
  if split_mode == "only" then
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
    pcall(vim.cmd, "silent! only")
  elseif split_mode == "float" then
    local cols = vim.o.columns
    local lines = vim.o.lines
    local w = math.max(40, math.floor(cols * 0.85))
    local h = math.max(15, math.floor(lines * 0.85))
    win = vim.api.nvim_open_win(buf, true, {
      relative = "editor",
      width = w,
      height = h,
      row = math.max(1, math.floor((lines - h) / 2) - 1),
      col = math.max(0, math.floor((cols - w) / 2)),
      style = "minimal",
      border = "rounded",
      title = " SuperMarkdown Browser Preview ",
      title_pos = "center",
    })
  elseif split_mode == "tab" then
    vim.cmd("tabnew")
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
  elseif split_mode == "split" then
    vim.cmd("botright split")
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
  else
    vim.cmd("botright vsplit")
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
    local target_w = split_width > 0 and split_width < 1
      and math.max(40, math.floor(vim.o.columns * split_width))
      or math.max(40, math.floor(split_width))
    pcall(vim.api.nvim_win_set_width, win, target_w)
  end

  pcall(vim.api.nvim_set_option_value, "number", false, { win = win })
  pcall(vim.api.nvim_set_option_value, "relativenumber", false, { win = win })
  pcall(vim.api.nvim_set_option_value, "signcolumn", "no", { win = win })
  pcall(vim.api.nvim_set_option_value, "foldcolumn", "0", { win = win })

  term_win = win
  term_buf = buf

  local term_opts = {
    on_exit = function()
      vim.schedule(function()
        if term_buf == buf then
          M.close_terminal()
        end
      end)
    end,
  }

  local ok_term, job_id
  if vim.fn.has("nvim-0.11") == 1 then
    term_opts.term = true
    ok_term, job_id = pcall(vim.fn.jobstart, cmd, term_opts)
  else
    ok_term, job_id = pcall(vim.fn.termopen, cmd, term_opts)
  end

  if not ok_term or not job_id or job_id <= 0 then
    M.close_terminal()
    if source_win and vim.api.nvim_win_is_valid(source_win) then
      pcall(vim.api.nvim_set_current_win, source_win)
    end
    return false
  end

  term_job_id = job_id
  current_url = url
  last_term_opts = vim.tbl_extend("force", {}, opts, { reload = nil })

  M._attach_terminal_keymaps(buf)
  update_terminal_winbar()

  if split_mode ~= "only" and not opts.focus and source_win and vim.api.nvim_win_is_valid(source_win) then
    pcall(vim.api.nvim_set_current_win, source_win)
  end

  -- Suppress duplicate inline Mermaid PNG/ASCII renders in the source buffer while the browser preview is open
  if active_buf and vim.api.nvim_buf_is_valid(active_buf) then
    local ok_gfx, gfx = pcall(require, "super-markdown.mermaid.graphics")
    if ok_gfx and gfx and gfx.clear_buffer then
      gfx.clear_buffer(active_buf)
    end
    local ok_r, r_mod = pcall(require, "super-markdown.render")
    if ok_r and r_mod and r_mod.is_enabled and r_mod.is_enabled(active_buf) then
      vim.schedule(function()
        if vim.api.nvim_buf_is_valid(active_buf) then
          r_mod.render(active_buf, true)
        end
      end)
    end
  end

  return true
end

--- Open current Markdown file in VS Code at current cursor line:col
--- @param bufnr? number
--- @param opts? table { new_window?: boolean }
--- @return boolean ok
function M.open_in_vscode(bufnr, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}
  if not vim.api.nvim_buf_is_valid(bufnr) then
    vim.notify("SuperMarkdown: Invalid buffer", vim.log.levels.WARN)
    return false
  end

  local file_path = vim.api.nvim_buf_get_name(bufnr)
  if file_path == "" then
    vim.notify("SuperMarkdown: Save the buffer to a file before opening in VS Code", vim.log.levels.WARN)
    return false
  end

  local code_bin = nil
  for _, candidate in ipairs({ "code", "code.cmd", "code.exe", "code-insiders", "codium" }) do
    if vim.fn.executable(candidate) == 1 then
      code_bin = candidate
      break
    end
  end

  if not code_bin then
    vim.notify("SuperMarkdown: VS Code CLI ('code') not found in PATH. Install the 'code' shell command from VS Code.", vim.log.levels.ERROR)
    return false
  end

  local pos = vim.api.nvim_win_get_cursor(0)
  local line = pos[1] or 1
  local col = (pos[2] or 0) + 1

  -- If calling Windows code.exe from WSL, convert path via wslpath
  local target_path = file_path
  if is_wsl() and code_bin:match("%.exe$") and vim.fn.executable("wslpath") == 1 then
    local win_path = vim.fn.system({ "wslpath", "-w", file_path }):gsub("%s+$", "")
    if vim.v.shell_error == 0 and win_path ~= "" then
      target_path = win_path
    end
  end

  local cmd = { code_bin }
  if opts.new_window then
    table.insert(cmd, "--new-window")
  else
    table.insert(cmd, "--reuse-window")
  end
  table.insert(cmd, "--goto")
  table.insert(cmd, string.format("%s:%d:%d", target_path, line, col))

  local ok = pcall(vim.fn.jobstart, cmd, { detach = true })
  if ok then
    vim.notify(string.format("SuperMarkdown: Opened %s:%d in VS Code", vim.fs.basename(file_path), line), vim.log.levels.INFO)
    return true
  end

  vim.notify("SuperMarkdown: Failed to launch VS Code", vim.log.levels.ERROR)
  return false
end

--- Build the JSON payload representing the active Markdown buffer
local function url_decode(str)
  if not str then return "" end
  str = str:gsub("+", " ")
  return (str:gsub("%%(%x%x)", function(h)
    return string.char(tonumber(h, 16))
  end))
end

local cached_state_key = nil
local cached_state_json = nil

local LAYOUT_ALIASES = {
  center = "centered",
  centered = "centered",
  default = "centered",
  wide = "wide",
  full = "full",
  fullscreen = "full",
  ["full-width"] = "full",
  full_width = "full",
}

local function normalize_layout(mode)
  if type(mode) ~= "string" then
    return nil
  end
  return LAYOUT_ALIASES[vim.trim(mode):lower()]
end

--- Get the active web preview page layout ("centered" | "wide" | "full")
--- @return string
function M.get_layout()
  local web_cfg = (config.options and config.options.web_preview) or {}
  return normalize_layout(web_cfg.layout) or "centered"
end

--- Set or cycle web_preview.layout ("centered" | "wide" | "full")
--- @param mode? string
--- @param opts? table { silent?: boolean }
--- @return string active_layout
function M.set_layout(mode, opts)
  opts = opts or {}
  config.options.web_preview = config.options.web_preview or {}
  local cur = M.get_layout()
  local next_layout
  if not mode or mode == "" or mode == "cycle" or mode == "toggle" then
    local order = { "centered", "wide", "full" }
    local idx = 1
    for i, m in ipairs(order) do
      if m == cur then
        idx = i
        break
      end
    end
    next_layout = order[(idx % #order) + 1]
  else
    next_layout = normalize_layout(mode)
    if not next_layout then
      if not opts.silent then
        vim.notify("SuperMarkdown: Invalid web preview layout '" .. tostring(mode) .. "' (use: centered, wide, full)", vim.log.levels.WARN)
      end
      return cur
    end
  end
  config.options.web_preview.layout = next_layout
  cached_state_key = nil
  cached_state_json = nil
  if not opts.silent then
    vim.notify("SuperMarkdown: Web Preview Layout ➔ " .. next_layout, vim.log.levels.INFO)
  end
  return next_layout
end

local THEME_ORDER = {
  "dark",
  "light",
  "sepia",
  "solarized-light",
  "nord",
  "gruvbox",
  "catppuccin",
  "high-contrast",
}

local THEME_ALIASES = {
  auto = "auto",
  dark = "dark",
  ["tokyo-night"] = "dark",
  tokyonight = "dark",
  light = "light",
  github = "light",
  ["github-light"] = "light",
  sepia = "sepia",
  paper = "sepia",
  warm = "sepia",
  ["solarized-light"] = "solarized-light",
  solarized = "solarized-light",
  nord = "nord",
  gruvbox = "gruvbox",
  ["gruvbox-dark"] = "gruvbox",
  catppuccin = "catppuccin",
  mocha = "catppuccin",
  ["high-contrast"] = "high-contrast",
  high_contrast = "high-contrast",
  hc = "high-contrast",
}

local function normalize_theme(name)
  if type(name) ~= "string" then
    return nil
  end
  return THEME_ALIASES[vim.trim(name):lower()]
end

--- Get the active web preview reading theme (resolves "auto" via vim.o.background)
--- @return string
function M.get_theme()
  local web_cfg = (config.options and config.options.web_preview) or {}
  local raw = normalize_theme(web_cfg.theme)
  if raw and raw ~= "auto" then
    return raw
  end
  return vim.o.background == "light" and "light" or "dark"
end

--- Set or cycle web_preview.theme
--- @param name? string ("auto" | "dark" | "light" | "sepia" | "solarized-light" | "nord" | "gruvbox" | "catppuccin" | "high-contrast" | "cycle")
--- @param opts? table { silent?: boolean }
--- @return string active_theme
function M.set_theme(name, opts)
  opts = opts or {}
  config.options.web_preview = config.options.web_preview or {}
  local cur = M.get_theme()
  local next_theme
  if not name or name == "" or name == "cycle" or name == "toggle" then
    local idx = 1
    for i, t in ipairs(THEME_ORDER) do
      if t == cur then
        idx = i
        break
      end
    end
    next_theme = THEME_ORDER[(idx % #THEME_ORDER) + 1]
  else
    next_theme = normalize_theme(name)
    if not next_theme then
      if not opts.silent then
        vim.notify(
          "SuperMarkdown: Invalid web preview theme '" .. tostring(name) .. "' (use: auto, dark, light, sepia, solarized-light, nord, gruvbox, catppuccin, high-contrast)",
          vim.log.levels.WARN
        )
      end
      return cur
    end
  end
  config.options.web_preview.theme = next_theme
  cached_state_key = nil
  cached_state_json = nil
  local resolved = M.get_theme()
  if not opts.silent then
    local label = next_theme == "auto" and ("auto (" .. resolved .. ")") or resolved
    vim.notify("SuperMarkdown: Web Preview Theme ➔ " .. label, vim.log.levels.INFO)
  end
  return resolved
end

local function get_state_payload()
  local bufnr = active_buf
  if not (bufnr and vim.api.nvim_buf_is_valid(bufnr)) then
    bufnr = vim.api.nvim_get_current_buf()
  end

  local tick = (bufnr and vim.api.nvim_buf_is_valid(bufnr)) and vim.api.nvim_buf_get_changedtick(bufnr) or 0
  local theme = M.get_theme()
  local layout = M.get_layout()
  local ok_diff, spec_diff = pcall(require, "super-markdown.spec.diff")
  local diff_base = (ok_diff and bufnr and vim.api.nvim_buf_is_valid(bufnr) and spec_diff.get_base_mode and spec_diff.get_base_mode(bufnr)) or "HEAD"
  local diff_gen = (ok_diff and spec_diff.get_cache_generation and spec_diff.get_cache_generation()) or 0

  -- Fast-path: 700ms browser polls return cached JSON in O(1) when buffer/cursor/diff/theme/layout haven't changed
  local state_key = string.format("%d:%d:%d:%d:%s:%d:%s:%s", bufnr or 0, active_version or 0, tick, active_cursor_line or 1, diff_base, diff_gen, theme, layout)
  if cached_state_json and cached_state_key == state_key then
    return cached_state_json
  end

  local lines = {}
  local filename = "Untitled.md"
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local name = vim.api.nvim_buf_get_name(bufnr)
    if name ~= "" then
      filename = vim.fs.basename(name)
    end
  end

  -- Include git diff summary, active base ref, branches, and changed section titles
  local diff_stats = { added = 0, modified = 0, deleted = 0 }
  local diff_hunks = {}
  local diff_branches = { "HEAD", "index", "merge-base", "checkpoint" }
  local changed_sections = {}
  local is_interactive = #vim.api.nvim_list_uis() > 0
  if ok_diff and bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    local hunks, stats = spec_diff.compute_diff(bufnr, diff_base, { non_blocking = is_interactive })
    diff_stats = stats or diff_stats
    for _, h in ipairs(hunks or {}) do
      table.insert(diff_hunks, {
        type = h.type,
        start_line = h.start_line,
        end_line = h.end_line,
        old_lines = h.old_lines or {},
        new_lines = h.new_lines or {},
      })
    end
    if spec_diff.list_git_branches then
      local seen = { HEAD = true, index = true, ["merge-base"] = true, checkpoint = true }
      for _, br in ipairs(spec_diff.list_git_branches(bufnr, { non_blocking = is_interactive }) or {}) do
        if not seen[br] then
          seen[br] = true
          table.insert(diff_branches, br)
        end
      end
    end
    if spec_diff.get_section_diffs then
      local ok_an, analyzer = pcall(require, "super-markdown.spec.analyzer")
      local sec_diffs = spec_diff.get_section_diffs(bufnr, diff_base) or {}
      local analysis = ok_an and analyzer.analyze and analyzer.analyze(bufnr) or nil
      for _, sec in ipairs((analysis and analysis.sections) or {}) do
        local sd = sec_diffs[sec.lnum]
        if (sd and (sd.added > 0 or sd.modified > 0 or sd.deleted > 0)) or sec.approval_stale then
          table.insert(changed_sections, {
            title = sec.title,
            lnum = sec.lnum,
            added = sd and sd.added or 0,
            modified = sd and sd.modified or 0,
            deleted = sd and sd.deleted or 0,
            stale = sec.approval_stale == true,
          })
        end
      end
    end
  end

  local encoded = vim.json.encode({
    version = active_version,
    tick = tick,
    filename = filename,
    theme = theme,
    layout = layout,
    cursor_line = active_cursor_line,
    total_lines = math.max(1, #lines),
    markdown = table.concat(lines, "\n"),
    diff_base = diff_base,
    diff_branches = diff_branches,
    diff_stats = diff_stats,
    diff_hunks = diff_hunks,
    changed_sections = changed_sections,
  })
  cached_state_key = state_key
  cached_state_json = encoded
  return encoded
end

--- Build the standalone HTML page with Mermaid.js + Marked + Color Syntax Highlighting + Spec Callouts + Branch Diff Focus
function M._build_html()
  local default_layout = M.get_layout()
  local default_theme = M.get_theme()
  local is_light_theme = (default_theme == "light" or default_theme == "sepia" or default_theme == "solarized-light")
  local body_class = (default_layout == "full" and "layout-full wide" or ("layout-" .. default_layout))
    .. (is_light_theme and " light" or "")
  local tpl = [[<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>SuperMarkdown Live Preview</title>
  <script src="https://cdn.jsdelivr.net/npm/marked/marked.min.js"></script>
  <script src="https://cdn.jsdelivr.net/npm/mermaid@11/dist/mermaid.min.js"></script>
  <script src="https://cdn.jsdelivr.net/gh/highlightjs/cdn-release@11/build/highlight.min.js"></script>
  <style>
    :root {
      --bg: #1a1b26;
      --surface: #24283b;
      --code-bg: #16161e;
      --border: #3b4261;
      --fg: #c0caf5;
      --muted: #787c99;
      --accent: #7aa2f7;
      --green: #9ece6a;
      --amber: #e0af68;
      --red: #f7768e;
      --purple: #bb9af7;
      --cyan: #7dcfff;
      --orange: #ff9e64;
      --add-bg: rgba(158, 206, 106, 0.14);
      --mod-bg: rgba(224, 175, 104, 0.14);
      --del-bg: rgba(247, 118, 142, 0.14);
      /* Tokyo Night Dark syntax token palette */
      --syn-kw: #bb9af7;
      --syn-str: #9ece6a;
      --syn-num: #ff9e64;
      --syn-fn: #7aa2f7;
      --syn-type: #2ac3de;
      --syn-comment: #565f89;
      --syn-attr: #73daca;
      --syn-op: #89ddff;
      --syn-var: #c0caf5;
      --syn-tag: #f7768e;
    }
    body.light,
    body[data-theme="light"] {
      --bg: #ffffff;
      --surface: #f3f4f6;
      --code-bg: #f6f8fa;
      --border: #d1d5db;
      --fg: #1f2937;
      --muted: #6b7280;
      --accent: #2563eb;
      --green: #16a34a;
      --amber: #d97706;
      --red: #dc2626;
      --purple: #7c3aed;
      --cyan: #0284c7;
      --orange: #ea580c;
      --add-bg: rgba(22, 163, 74, 0.10);
      --mod-bg: rgba(217, 119, 6, 0.10);
      --del-bg: rgba(220, 38, 38, 0.10);
      /* GitHub Light syntax token palette */
      --syn-kw: #cf222e;
      --syn-str: #0a3069;
      --syn-num: #0550ae;
      --syn-fn: #8250df;
      --syn-type: #953800;
      --syn-comment: #6e7781;
      --syn-attr: #116329;
      --syn-op: #0550ae;
      --syn-var: #24292f;
      --syn-tag: #116329;
    }
    body[data-theme="sepia"] {
      --bg: #f6efe2;
      --surface: #ece2cf;
      --code-bg: #efe6d5;
      --border: #d5c5ab;
      --fg: #3b2f26;
      --muted: #7a6855;
      --accent: #9a4d1a;
      --green: #3f7d20;
      --amber: #b45309;
      --red: #b91c1c;
      --purple: #7c3aed;
      --cyan: #0e7490;
      --orange: #c2410c;
      --add-bg: rgba(63, 125, 32, 0.12);
      --mod-bg: rgba(180, 83, 9, 0.13);
      --del-bg: rgba(185, 28, 28, 0.11);
      --syn-kw: #9a3412;
      --syn-str: #166534;
      --syn-num: #92400e;
      --syn-fn: #6b21a8;
      --syn-type: #0e7490;
      --syn-comment: #8c7a66;
      --syn-attr: #3f6212;
      --syn-op: #9a4d1a;
      --syn-var: #3b2f26;
      --syn-tag: #9a3412;
    }
    body[data-theme="solarized-light"] {
      --bg: #fdf6e3;
      --surface: #eee8d5;
      --code-bg: #f5efdc;
      --border: #d3cbb7;
      --fg: #586e75;
      --muted: #839496;
      --accent: #268bd2;
      --green: #859900;
      --amber: #b58900;
      --red: #dc322f;
      --purple: #6c71c4;
      --cyan: #2aa198;
      --orange: #cb4b16;
      --add-bg: rgba(133, 153, 0, 0.12);
      --mod-bg: rgba(181, 137, 0, 0.13);
      --del-bg: rgba(220, 50, 47, 0.11);
      --syn-kw: #859900;
      --syn-str: #2aa198;
      --syn-num: #d33682;
      --syn-fn: #268bd2;
      --syn-type: #b58900;
      --syn-comment: #93a1a1;
      --syn-attr: #6c71c4;
      --syn-op: #cb4b16;
      --syn-var: #586e75;
      --syn-tag: #268bd2;
    }
    body[data-theme="nord"] {
      --bg: #2e3440;
      --surface: #3b4252;
      --code-bg: #272c36;
      --border: #4c566a;
      --fg: #eceff4;
      --muted: #9aa5b8;
      --accent: #88c0d0;
      --green: #a3be8c;
      --amber: #ebcb8b;
      --red: #bf616a;
      --purple: #b48ead;
      --cyan: #8fbcbb;
      --orange: #d08770;
      --add-bg: rgba(163, 190, 140, 0.15);
      --mod-bg: rgba(235, 203, 139, 0.15);
      --del-bg: rgba(191, 97, 106, 0.16);
      --syn-kw: #81a1c1;
      --syn-str: #a3be8c;
      --syn-num: #b48ead;
      --syn-fn: #88c0d0;
      --syn-type: #8fbcbb;
      --syn-comment: #6c7891;
      --syn-attr: #ebcb8b;
      --syn-op: #81a1c1;
      --syn-var: #eceff4;
      --syn-tag: #81a1c1;
    }
    body[data-theme="gruvbox"] {
      --bg: #282828;
      --surface: #32302f;
      --code-bg: #1d2021;
      --border: #504945;
      --fg: #ebdbb2;
      --muted: #a89984;
      --accent: #fabd2f;
      --green: #b8bb26;
      --amber: #fe8019;
      --red: #fb4934;
      --purple: #d3869b;
      --cyan: #8ec07c;
      --orange: #fe8019;
      --add-bg: rgba(184, 187, 38, 0.14);
      --mod-bg: rgba(250, 189, 47, 0.14);
      --del-bg: rgba(251, 73, 52, 0.15);
      --syn-kw: #fb4934;
      --syn-str: #b8bb26;
      --syn-num: #d3869b;
      --syn-fn: #fabd2f;
      --syn-type: #83a598;
      --syn-comment: #928374;
      --syn-attr: #8ec07c;
      --syn-op: #fe8019;
      --syn-var: #ebdbb2;
      --syn-tag: #fb4934;
    }
    body[data-theme="catppuccin"] {
      --bg: #1e1e2e;
      --surface: #28283c;
      --code-bg: #181825;
      --border: #45475a;
      --fg: #cdd6f4;
      --muted: #9399b2;
      --accent: #b4befe;
      --green: #a6e3a1;
      --amber: #f9e2af;
      --red: #f38ba8;
      --purple: #cba6f7;
      --cyan: #89dceb;
      --orange: #fab387;
      --add-bg: rgba(166, 227, 161, 0.14);
      --mod-bg: rgba(249, 226, 175, 0.14);
      --del-bg: rgba(243, 139, 168, 0.15);
      --syn-kw: #cba6f7;
      --syn-str: #a6e3a1;
      --syn-num: #fab387;
      --syn-fn: #89b4fa;
      --syn-type: #f9e2af;
      --syn-comment: #7f849c;
      --syn-attr: #94e2d5;
      --syn-op: #89dceb;
      --syn-var: #cdd6f4;
      --syn-tag: #f38ba8;
    }
    body[data-theme="high-contrast"] {
      --bg: #000000;
      --surface: #0d1117;
      --code-bg: #0a0c10;
      --border: #6e7681;
      --fg: #ffffff;
      --muted: #c9d1d9;
      --accent: #79c0ff;
      --green: #56d364;
      --amber: #e3b341;
      --red: #ff7b72;
      --purple: #d2a8ff;
      --cyan: #56d4dd;
      --orange: #ffa657;
      --add-bg: rgba(86, 211, 100, 0.18);
      --mod-bg: rgba(227, 179, 65, 0.20);
      --del-bg: rgba(255, 123, 114, 0.20);
      --syn-kw: #ff7b72;
      --syn-str: #a5d6ff;
      --syn-num: #79c0ff;
      --syn-fn: #d2a8ff;
      --syn-type: #ffa657;
      --syn-comment: #8b949e;
      --syn-attr: #56d364;
      --syn-op: #79c0ff;
      --syn-var: #ffffff;
      --syn-tag: #7ee787;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      background: var(--bg);
      color: var(--fg);
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
      line-height: 1.65;
    }
    header {
      position: sticky;
      top: 0;
      z-index: 20;
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
      padding: 10px 20px;
      background: var(--surface);
      border-bottom: 1px solid var(--border);
      font-size: 13px;
    }
    .title { font-weight: 600; color: var(--accent); display: flex; align-items: center; gap: 8px; }
    .dot { width: 8px; height: 8px; border-radius: 50%; background: var(--green); display: inline-block; }
    .controls { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
    .badge { padding: 2px 8px; border-radius: 999px; font-weight: 600; font-size: 12px; }
    .b-add { background: var(--add-bg); color: var(--green); }
    .b-mod { background: var(--mod-bg); color: var(--amber); }
    .b-del { background: var(--del-bg); color: var(--red); }
    button {
      background: var(--bg);
      color: var(--fg);
      border: 1px solid var(--border);
      border-radius: 6px;
      padding: 4px 10px;
      cursor: pointer;
      font-size: 12px;
    }
    button:hover { border-color: var(--accent); color: var(--accent); }
    #addr-form {
      display: flex;
      align-items: center;
      gap: 4px;
      flex: 1;
      max-width: 420px;
      min-width: 140px;
    }
    #addr-bar {
      flex: 1;
      min-width: 0;
      background: var(--bg);
      color: var(--fg);
      border: 1px solid var(--border);
      border-radius: 6px;
      padding: 4px 10px;
      font-size: 12px;
      outline: none;
    }
    #addr-bar:focus { border-color: var(--accent); }
    #btn-close {
      border-color: var(--red);
      color: var(--red);
      font-weight: 600;
    }
    #btn-close:hover {
      background: var(--del-bg);
      border-color: var(--red);
      color: var(--red);
    }
    body.serif {
      font-family: "Iowan Old Style", "Palatino Linotype", Palatino, Georgia, Cambria, "Times New Roman", serif;
      font-size: 17px;
      line-height: 1.75;
    }
    .layout { display: flex; width: 100%; min-height: calc(100vh - 46px); }
    #toc-sidebar {
      width: var(--toc-width, 240px);
      min-width: 160px;
      max-width: 65vw;
      flex-shrink: 0;
      border-right: 1px solid var(--border);
      background: var(--surface);
      padding: 0;
      position: sticky;
      top: 46px;
      height: calc(100vh - 46px);
      overflow: hidden;
      font-size: 13px;
      display: none;
    }
    #toc-sidebar.open { display: flex; flex-direction: column; }
    .toc-filter-wrap {
      display: flex;
      align-items: center;
      gap: 4px;
      padding: 10px 10px 8px;
      border-bottom: 1px solid var(--border);
      background: var(--surface);
      flex-shrink: 0;
    }
    #toc-filter {
      flex: 1;
      min-width: 0;
      background: var(--bg);
      color: var(--fg);
      border: 1px solid var(--border);
      border-radius: 6px;
      padding: 5px 8px;
      font-size: 12px;
      outline: none;
    }
    #toc-filter:focus { border-color: var(--accent); }
    #toc-filter-count {
      font-size: 11px;
      color: var(--muted);
      font-variant-numeric: tabular-nums;
      white-space: nowrap;
      display: none;
    }
    #toc-filter-count.visible { display: inline; }
    #toc-filter-clear {
      display: none;
      padding: 2px 6px;
      font-size: 11px;
      line-height: 1.2;
      color: var(--muted);
    }
    #toc-filter-clear.visible { display: inline-flex; align-items: center; justify-content: center; }
    #toc-list {
      flex: 1;
      overflow-y: auto;
      padding: 8px 10px 16px;
    }
    #toc-list a.toc-hidden { display: none; }
    #toc-list a.toc-focused { background: var(--bg); color: var(--accent); outline: 1px solid var(--accent); }
    #toc-list mark.toc-match {
      background: var(--mod-bg);
      color: var(--amber);
      border-radius: 2px;
      padding: 0 1px;
    }
    #toc-empty {
      display: none;
      padding: 12px 14px;
      color: var(--muted);
      font-size: 12px;
      font-style: italic;
    }
    #toc-empty.visible { display: block; }
    #toc-resizer {
      display: none;
      width: 6px;
      margin-left: -3px;
      margin-right: -3px;
      flex-shrink: 0;
      cursor: col-resize;
      position: sticky;
      top: 46px;
      height: calc(100vh - 46px);
      z-index: 15;
      background: transparent;
      transition: background 0.12s ease;
    }
    #toc-sidebar.open + #toc-resizer { display: block; }
    #toc-resizer:hover,
    #toc-resizer.dragging,
    #toc-resizer:focus-visible {
      background: var(--accent);
      outline: none;
    }
    body.resizing-toc {
      cursor: col-resize;
      user-select: none;
    }
    #toc-sidebar a {
      display: block;
      padding: 4px 8px;
      border-radius: 5px;
      text-decoration: none;
      color: var(--fg);
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
    }
    #toc-sidebar a:hover { background: var(--bg); color: var(--accent); }
    button.active { border-color: var(--accent); color: var(--accent); font-weight: 600; }
    .layout-switch {
      display: inline-flex;
      align-items: center;
      background: var(--bg);
      border: 1px solid var(--border);
      border-radius: 6px;
      padding: 1px;
      gap: 1px;
    }
    .layout-switch button {
      border: none;
      border-radius: 4px;
      padding: 3px 8px;
      background: transparent;
      color: var(--muted);
      font-size: 12px;
      line-height: 1.25;
    }
    .layout-switch button:hover {
      color: var(--fg);
      background: var(--surface);
    }
    .layout-switch button.active {
      background: var(--accent);
      color: var(--bg);
      font-weight: 600;
    }
    main {
      flex: 1;
      width: 100%;
      max-width: 1120px;
      margin: 0 auto;
      padding: 28px 32px 80px;
      min-width: 0;
      transition: max-width 0.15s ease, padding 0.15s ease;
    }
    body.layout-wide main { max-width: 1480px; }
    body.layout-full main,
    body.wide main {
      max-width: none;
      margin: 0;
      padding: 24px 28px 80px;
    }
    article img {
      max-width: 100%;
      height: auto;
      border-radius: 8px;
      display: block;
      margin: 16px auto;
      cursor: zoom-in;
    }
    h1, h2, h3, h4 { color: var(--accent); border-bottom: 1px solid var(--border); padding-bottom: 4px; margin-top: 1.6em; }
    h3, h4 { border-bottom: none; }
    a { color: var(--accent); }
    code { background: var(--surface); padding: 2px 6px; border-radius: 4px; font-size: 0.9em; font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace; }
    pre { background: var(--code-bg); padding: 14px; border-radius: 8px; overflow-x: auto; border: 1px solid var(--border); line-height: 1.55; }
    pre code { background: transparent; padding: 0; font-size: 13px; color: var(--fg); }
    .code-block { margin: 16px 0; border-radius: 8px; border: 1px solid var(--border); background: var(--code-bg); overflow: hidden; }
    .code-block-header {
      display: flex; align-items: center; justify-content: space-between;
      padding: 5px 12px; background: var(--surface); border-bottom: 1px solid var(--border);
      font-size: 11.5px; color: var(--muted); font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
    }
    .code-lang-pill { color: var(--cyan); font-weight: 600; text-transform: uppercase; letter-spacing: 0.04em; }
    .code-block pre { margin: 0; border: none; border-radius: 0; }
    /* Unified Highlight.js + Built-in Fallback Color Syntax Tokens */
    .hljs-keyword, .hljs-selector-tag, .hljs-doctag, .tok-kw { color: var(--syn-kw); font-weight: 600; }
    .hljs-string, .hljs-regexp, .hljs-template-tag, .tok-str { color: var(--syn-str); }
    .hljs-number, .hljs-literal, .hljs-symbol, .hljs-bullet, .tok-num { color: var(--syn-num); }
    .hljs-title, .hljs-title.function_, .hljs-section, .tok-fn { color: var(--syn-fn); font-weight: 600; }
    .hljs-type, .hljs-title.class_, .hljs-built_in, .hljs-class, .tok-type { color: var(--syn-type); }
    .hljs-comment, .hljs-quote, .tok-comment { color: var(--syn-comment); font-style: italic; }
    .hljs-attr, .hljs-attribute, .hljs-property, .hljs-params, .tok-attr { color: var(--syn-attr); }
    .hljs-operator, .hljs-punctuation, .hljs-meta, .tok-op { color: var(--syn-op); }
    .hljs-variable, .hljs-template-variable, .tok-var { color: var(--syn-var); }
    .hljs-tag, .hljs-name, .tok-tag { color: var(--syn-tag); }
    .hljs-addition, .tok-add { color: var(--green); background: var(--add-bg); display: inline-block; width: 100%; }
    .hljs-deletion, .tok-del { color: var(--red); background: var(--del-bg); display: inline-block; width: 100%; }
    #diff-base-select,
    #theme-select {
      background: var(--bg); color: var(--fg); border: 1px solid var(--border);
      border-radius: 6px; padding: 4px 8px; font-size: 12px; cursor: pointer; max-width: 170px;
    }
    #diff-base-select:hover,
    #theme-select:hover { border-color: var(--accent); }
    .section-changed { border-left: 3px solid var(--amber); padding-left: 12px; }
    .section-dimmed { display: none !important; }
    #changes-focus-banner {
      display: none; margin-bottom: 16px; padding: 10px 14px; border-radius: 8px;
      background: var(--mod-bg); border: 1px solid var(--amber); color: var(--fg);
      font-size: 13px; align-items: center; justify-content: space-between; gap: 10px;
    }
    #changes-focus-banner.open { display: flex; }
    table { border-collapse: collapse; width: 100%; margin: 16px 0; }
    th, td { border: 1px solid var(--border); padding: 8px 12px; text-align: left; }
    th { background: var(--surface); }
    blockquote {
      margin: 14px 0;
      padding: 10px 16px;
      border-left: 4px solid var(--accent);
      background: var(--surface);
      border-radius: 0 6px 6px 0;
    }
    blockquote.callout-approved { border-left-color: var(--green); background: var(--add-bg); }
    blockquote.callout-rejected, blockquote.callout-danger, blockquote.callout-security { border-left-color: var(--red); background: var(--del-bg); }
    blockquote.callout-question, blockquote.callout-agent { border-left-color: var(--purple); }
    blockquote.callout-warning, blockquote.callout-review, blockquote.callout-risk { border-left-color: var(--amber); background: var(--mod-bg); }
    .mermaid-wrap {
      position: relative;
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 10px;
      margin: 18px 0;
      overflow: hidden;
    }
    .mermaid-wrap:hover { border-color: var(--accent); }
    .mermaid-toolbar {
      display: flex;
      justify-content: space-between;
      align-items: center;
      gap: 8px;
      padding: 6px 12px;
      background: var(--code-bg);
      border-bottom: 1px solid var(--border);
      font-size: 11px;
    }
    .mermaid-toolbar-left {
      display: flex;
      align-items: center;
      gap: 6px;
      color: var(--muted);
      font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
    }
    .mermaid-svg-badge {
      color: var(--cyan);
      font-weight: 600;
      letter-spacing: 0.04em;
    }
    .mermaid-toolbar-actions {
      display: flex;
      align-items: center;
      gap: 6px;
      flex-wrap: wrap;
    }
    .mermaid-toolbar .zoom-pill {
      font-size: 11px;
      color: var(--muted);
      min-width: 40px;
      text-align: center;
      font-variant-numeric: tabular-nums;
    }
    .mermaid-toolbar button {
      padding: 2px 8px;
      font-size: 11px;
      background: var(--bg);
      opacity: 0.92;
    }
    .mermaid-toolbar button:hover { opacity: 1; }
    .mermaid-viewport {
      padding: 20px;
      overflow: auto;
      text-align: center;
      cursor: zoom-in;
    }
    .mermaid-viewport svg {
      display: block;
      margin: 0 auto;
      max-width: none;
      height: auto;
      shape-rendering: geometricPrecision;
      text-rendering: geometricPrecision;
    }
    .mermaid-source-drawer {
      display: none;
      text-align: left;
      border-top: 1px solid var(--border);
      padding: 12px 16px;
      background: var(--code-bg);
      cursor: auto;
    }
    .mermaid-source-drawer.open { display: block; }
    .mermaid-source-drawer pre { margin: 0; font-size: 12.5px; border: none; padding: 0; }
    #diff-panel {
      display: none;
      margin-bottom: 24px;
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 10px;
      padding: 14px 16px;
    }
    #diff-panel.open { display: block; }
    .diff-hunk { margin: 10px 0; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12.5px; }
    .diff-line { padding: 2px 8px; white-space: pre-wrap; border-radius: 3px; }
    .diff-del { background: var(--del-bg); color: var(--red); }
    .diff-add { background: var(--add-bg); color: var(--green); }
    #modal {
      display: none;
      position: fixed;
      inset: 0;
      z-index: 50;
      background: rgba(0, 0, 0, 0.88);
      align-items: center;
      justify-content: center;
      padding: 16px;
    }
    #modal.open { display: flex; }
    #modal-toolbar {
      position: fixed;
      top: 18px;
      right: 24px;
      z-index: 60;
      display: flex;
      align-items: center;
      gap: 6px;
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 8px;
      padding: 6px 8px;
      box-shadow: 0 6px 24px rgba(0, 0, 0, 0.45);
    }
    #modal-zoom-label {
      font-size: 12px;
      font-weight: 600;
      color: var(--fg);
      min-width: 48px;
      text-align: center;
      font-variant-numeric: tabular-nums;
    }
    #modal-inner {
      background: var(--bg);
      border: 1px solid var(--border);
      border-radius: 12px;
      width: 96vw;
      height: 92vh;
      overflow: auto;
      position: relative;
      display: flex;
      cursor: grab;
    }
    #modal-inner.dragging { cursor: grabbing; user-select: none; }
    #modal-stage {
      margin: auto;
      padding: 32px;
      flex-shrink: 0;
      display: flex;
      align-items: center;
      justify-content: center;
    }
    #modal-stage svg, #modal-stage img {
      display: block;
      max-width: none !important;
      max-height: none !important;
      min-width: 0 !important;
      shape-rendering: geometricPrecision;
      text-rendering: geometricPrecision;
    }
    #modal-close { font-size: 13px; padding: 4px 12px; }
  </style>
</head>
<body class="{{BODY_CLASS}}" data-default-layout="{{DEFAULT_LAYOUT}}" data-theme="{{DEFAULT_THEME}}" data-default-theme="{{DEFAULT_THEME}}">
  <header>
    <div class="title"><span class="dot"></span><span id="filename">SuperMarkdown</span></div>
    <form id="addr-form" onsubmit="navigateAddressBar(event)">
      <input id="addr-bar" type="text" placeholder="Enter URL or search (e.g. github.com)..." aria-label="Address bar" />
      <button type="submit" title="Go to URL">Go</button>
    </form>
    <div class="controls">
      <span id="diff-badges"></span>
      <select id="diff-base-select" title="Compare changes against HEAD or another branch" onchange="changeDiffBase(this.value)">
        <option value="HEAD">vs HEAD</option>
      </select>
      <button id="btn-changes-only" onclick="toggleChangesOnly()" title="Focus only changed sections vs selected branch/HEAD">Changes Only</button>
      <button id="btn-toc" onclick="toggleToc()">TOC</button>
      <button id="btn-sync" class="active" onclick="toggleSync()">Sync</button>
      <button id="btn-serif" onclick="toggleSerif()">Aa</button>
      <div class="layout-switch" id="layout-switch" role="group" aria-label="Page width layout">
        <button type="button" id="btn-layout-centered" class="{{ACTIVE_CENTERED}}" data-layout="centered" onclick="setLayout('centered')" title="Centered reading layout (1120px)">Center</button>
        <button type="button" id="btn-layout-wide" class="{{ACTIVE_WIDE}}" data-layout="wide" onclick="setLayout('wide')" title="Wide reading layout (1480px)">Wide</button>
        <button type="button" id="btn-layout-full" class="{{ACTIVE_FULL}}" data-layout="full" onclick="setLayout('full')" title="Full screen width layout (100%)">Full</button>
      </div>
      <button id="btn-diff" onclick="toggleDiff()">Git Diff</button>
      <select id="theme-select" title="Choose reading theme" aria-label="Reading theme" onchange="setTheme(this.value)">
        <optgroup label="Dark Reading">
          <option value="dark">Tokyo Night</option>
          <option value="nord">Nord</option>
          <option value="gruvbox">Gruvbox Dark</option>
          <option value="catppuccin">Catppuccin Mocha</option>
          <option value="high-contrast">High Contrast</option>
        </optgroup>
        <optgroup label="Light &amp; Paper">
          <option value="light">GitHub Light</option>
          <option value="sepia">Warm Sepia</option>
          <option value="solarized-light">Solarized Light</option>
        </optgroup>
      </select>
      <button id="btn-close" onclick="closePreview()" title="Close browser preview">✕ Close</button>
    </div>
  </header>
  <div class="layout">
    <aside id="toc-sidebar">
      <div class="toc-filter-wrap">
        <input id="toc-filter" type="text" placeholder="Filter TOC..." aria-label="Filter TOC headings" autocomplete="off" spellcheck="false" />
        <span id="toc-filter-count" aria-live="polite"></span>
        <button type="button" id="toc-filter-clear" onclick="clearTocFilter()" title="Clear filter (Esc)" aria-label="Clear TOC filter">✕</button>
      </div>
      <nav id="toc-list"></nav>
      <div id="toc-empty">No matching headings</div>
    </aside>
    <div id="toc-resizer" role="separator" aria-orientation="vertical" aria-label="Resize TOC sidebar" tabindex="0" title="Drag to resize TOC (double-click to reset)"></div>
    <main>
      <div id="changes-focus-banner"></div>
      <section id="diff-panel"></section>
      <article id="content">Loading preview...</article>
    </main>
  </div>
  <div id="modal" onclick="if (event.target === this) closeModal()">
    <div id="modal-toolbar">
      <button onclick="zoomModal(1 / 1.25)" title="Zoom out (-)">−</button>
      <span id="modal-zoom-label">100%</span>
      <button onclick="zoomModal(1.25)" title="Zoom in (+)">+</button>
      <button onclick="fitModalZoom()" title="Fit to screen (f)">Fit</button>
      <button onclick="resetModalZoom()" title="Native 100% (0)">100%</button>
      <button id="modal-download-svg" onclick="downloadModalSvg()" title="Download vector SVG">↓ SVG</button>
      <button id="modal-close" onclick="closeModal()">Close (Esc)</button>
    </div>
    <div id="modal-inner"><div id="modal-stage"></div></div>
  </div>
  <script>
    let lastKey = "";
    let lastCursor = -1;
    let userTheme = null;
    let syncEnabled = true;
    let changesOnlyMode = false;
    let lastDiffBase = "HEAD";
    let lastChangedSections = [];
    let modalZoom = 1.0;
    let diagramIdx = 0;
    let renderToken = 0;
    let isPolling = false;

    const THEME_ORDER = ["dark", "nord", "gruvbox", "catppuccin", "high-contrast", "light", "sepia", "solarized-light"];
    const VALID_THEMES = new Set(THEME_ORDER);
    const LIGHT_THEMES = new Set(["light", "sepia", "solarized-light"]);
    const THEME_STORAGE_KEY = "super-markdown-theme";
    const THEME_SERVER_STORAGE_KEY = "super-markdown-theme-server";
    let currentTheme = normalizeTheme(document.body.dataset.defaultTheme || "dark");
    let lastServerTheme = null;

    function normalizeTheme(name) {
      const t = String(name || "").trim().toLowerCase();
      if (VALID_THEMES.has(t)) return t;
      if (t === "paper" || t === "warm") return "sepia";
      if (t === "solarized") return "solarized-light";
      if (t === "mocha") return "catppuccin";
      if (t === "hc" || t === "high_contrast") return "high-contrast";
      return "dark";
    }

    function isLightTheme(name) {
      return LIGHT_THEMES.has(normalizeTheme(name));
    }

    const MERMAID_THEMES = {
      light: {
        background: "#ffffff", primaryColor: "#dbeafe", primaryTextColor: "#1e293b", primaryBorderColor: "#2563eb",
        secondaryColor: "#ede9fe", secondaryTextColor: "#3b0764", secondaryBorderColor: "#7c3aed",
        tertiaryColor: "#dcfce7", tertiaryTextColor: "#14532d", tertiaryBorderColor: "#16a34a",
        lineColor: "#475569", textColor: "#1f2937",
        noteBkgColor: "#fef3c7", noteTextColor: "#78350f", noteBorderColor: "#d97706",
        actorBkg: "#dbeafe", actorBorder: "#2563eb", actorTextColor: "#1e293b",
        clusterBkg: "#f8fafc", clusterBorder: "#94a3b8", edgeLabelBackground: "#ffffff",
      },
      sepia: {
        background: "#f6efe2", primaryColor: "#eadcc5", primaryTextColor: "#3b2f26", primaryBorderColor: "#9a4d1a",
        secondaryColor: "#e6d8e8", secondaryTextColor: "#3b2242", secondaryBorderColor: "#7c3aed",
        tertiaryColor: "#dde8d3", tertiaryTextColor: "#243b18", tertiaryBorderColor: "#3f7d20",
        lineColor: "#6d5b4b", textColor: "#3b2f26",
        noteBkgColor: "#f3e1b9", noteTextColor: "#5c3409", noteBorderColor: "#b45309",
        actorBkg: "#eadcc5", actorBorder: "#9a4d1a", actorTextColor: "#3b2f26",
        clusterBkg: "#efe6d5", clusterBorder: "#c4b092", edgeLabelBackground: "#f6efe2",
      },
      "solarized-light": {
        background: "#fdf6e3", primaryColor: "#e5eff5", primaryTextColor: "#073642", primaryBorderColor: "#268bd2",
        secondaryColor: "#ece8f6", secondaryTextColor: "#073642", secondaryBorderColor: "#6c71c4",
        tertiaryColor: "#eaf0d6", tertiaryTextColor: "#073642", tertiaryBorderColor: "#859900",
        lineColor: "#586e75", textColor: "#586e75",
        noteBkgColor: "#eee8d5", noteTextColor: "#586e75", noteBorderColor: "#b58900",
        actorBkg: "#e5eff5", actorBorder: "#268bd2", actorTextColor: "#073642",
        clusterBkg: "#eee8d5", clusterBorder: "#93a1a1", edgeLabelBackground: "#fdf6e3",
      },
      dark: {
        background: "#1a1b26", primaryColor: "#29355a", primaryTextColor: "#e0e7ff", primaryBorderColor: "#7aa2f7",
        secondaryColor: "#31244d", secondaryTextColor: "#e9d5ff", secondaryBorderColor: "#bb9af7",
        tertiaryColor: "#1f3a2e", tertiaryTextColor: "#d9f99d", tertiaryBorderColor: "#9ece6a",
        lineColor: "#7dcfff", textColor: "#c0caf5",
        noteBkgColor: "#3b2f1e", noteTextColor: "#fde68a", noteBorderColor: "#e0af68",
        actorBkg: "#29355a", actorBorder: "#7aa2f7", actorTextColor: "#c0caf5",
        clusterBkg: "#24283b", clusterBorder: "#565f89", edgeLabelBackground: "#1a1b26",
      },
      nord: {
        background: "#2e3440", primaryColor: "#3b4252", primaryTextColor: "#eceff4", primaryBorderColor: "#88c0d0",
        secondaryColor: "#434c5e", secondaryTextColor: "#e5e9f0", secondaryBorderColor: "#b48ead",
        tertiaryColor: "#36443d", tertiaryTextColor: "#e5e9f0", tertiaryBorderColor: "#a3be8c",
        lineColor: "#81a1c1", textColor: "#eceff4",
        noteBkgColor: "#434c5e", noteTextColor: "#ebcb8b", noteBorderColor: "#ebcb8b",
        actorBkg: "#3b4252", actorBorder: "#88c0d0", actorTextColor: "#eceff4",
        clusterBkg: "#353c4a", clusterBorder: "#4c566a", edgeLabelBackground: "#2e3440",
      },
      gruvbox: {
        background: "#282828", primaryColor: "#3c3836", primaryTextColor: "#ebdbb2", primaryBorderColor: "#fabd2f",
        secondaryColor: "#44343c", secondaryTextColor: "#ebdbb2", secondaryBorderColor: "#d3869b",
        tertiaryColor: "#343d2a", tertiaryTextColor: "#ebdbb2", tertiaryBorderColor: "#b8bb26",
        lineColor: "#8ec07c", textColor: "#ebdbb2",
        noteBkgColor: "#3c3836", noteTextColor: "#fabd2f", noteBorderColor: "#fe8019",
        actorBkg: "#3c3836", actorBorder: "#fabd2f", actorTextColor: "#ebdbb2",
        clusterBkg: "#32302f", clusterBorder: "#665c54", edgeLabelBackground: "#282828",
      },
      catppuccin: {
        background: "#1e1e2e", primaryColor: "#313244", primaryTextColor: "#cdd6f4", primaryBorderColor: "#b4befe",
        secondaryColor: "#362b47", secondaryTextColor: "#f5e0dc", secondaryBorderColor: "#cba6f7",
        tertiaryColor: "#243b30", tertiaryTextColor: "#cdd6f4", tertiaryBorderColor: "#a6e3a1",
        lineColor: "#89dceb", textColor: "#cdd6f4",
        noteBkgColor: "#38342a", noteTextColor: "#f9e2af", noteBorderColor: "#f9e2af",
        actorBkg: "#313244", actorBorder: "#b4befe", actorTextColor: "#cdd6f4",
        clusterBkg: "#28283c", clusterBorder: "#585b70", edgeLabelBackground: "#1e1e2e",
      },
      "high-contrast": {
        background: "#000000", primaryColor: "#0d1117", primaryTextColor: "#ffffff", primaryBorderColor: "#79c0ff",
        secondaryColor: "#161b22", secondaryTextColor: "#ffffff", secondaryBorderColor: "#d2a8ff",
        tertiaryColor: "#0b2214", tertiaryTextColor: "#ffffff", tertiaryBorderColor: "#56d364",
        lineColor: "#79c0ff", textColor: "#ffffff",
        noteBkgColor: "#161b22", noteTextColor: "#ffffff", noteBorderColor: "#e3b341",
        actorBkg: "#0d1117", actorBorder: "#79c0ff", actorTextColor: "#ffffff",
        clusterBkg: "#0a0c10", clusterBorder: "#8b949e", edgeLabelBackground: "#000000",
      },
    };

    function initMermaid(themeOrIsLight) {
      if (!window.mermaid) return;
      const themeName = typeof themeOrIsLight === "boolean"
        ? (themeOrIsLight ? "light" : "dark")
        : normalizeTheme(themeOrIsLight);
      const themeVars = MERMAID_THEMES[themeName] || MERMAID_THEMES.dark;
      mermaid.initialize({
        startOnLoad: false,
        theme: "base",
        themeVariables: themeVars,
        securityLevel: "loose",
        htmlLabels: false,
        flowchart: { htmlLabels: false, useMaxWidth: false },
        class: { htmlLabels: false },
        state: { htmlLabels: false },
        sequence: { useMaxWidth: false },
      });
    }

    initMermaid(currentTheme);

    function highlightMermaidSource(code) {
      return code.split("\n").map((line) => {
        if (/^\s*%%/.test(line)) {
          return `<span class="tok-comment">${escapeHtml(line)}</span>`;
        }
        let html = escapeHtml(line);
        // Highlight strings
        html = html.replace(/(&quot;[^&]*?&quot;|"[^"]*?")/g, '<span class="tok-str">$1</span>');
        // Highlight mermaid keywords
        html = html.replace(
          /\b(flowchart|graph|sequenceDiagram|classDiagram|stateDiagram-v2|stateDiagram|erDiagram|gantt|pie|mindmap|timeline|gitGraph|subgraph|end|participant|actor|Note|over|left of|right of|loop|alt|else|opt|par|and|rect|activate|deactivate|classDef|class|style|linkStyle|click|direction|TB|TD|BT|RL|LR)\b/g,
          '<span class="tok-kw">$1</span>'
        );
        // Highlight arrows and connectors
        html = html.replace(/(--&gt;|==&gt;|-\.-&gt;|--x|--o|&lt;--&gt;|---|-&gt;|-&gt;&gt;|--&gt;&gt;)/g, '<span class="tok-op">$1</span>');
        // Highlight node bracket labels & pipes
        html = html.replace(/(\|[^|]+\|)/g, '<span class="tok-attr">$1</span>');
        return html;
      }).join("\n");
    }

    function fallbackHighlight(code, lang) {
      const l = (lang || "").trim().toLowerCase();
      if (l === "mermaid" || l === "mmd") {
        return highlightMermaidSource(code);
      }
      if (l === "diff" || l === "patch") {
        return code.split("\n").map((line) => {
          const esc = escapeHtml(line);
          if (line.startsWith("+") && !line.startsWith("+++")) return `<span class="tok-add">${esc}</span>`;
          if (line.startsWith("-") && !line.startsWith("---")) return `<span class="tok-del">${esc}</span>`;
          if (line.startsWith("@@")) return `<span class="tok-kw">${esc}</span>`;
          return esc;
        }).join("\n");
      }
      // Generic token highlighter (comments, strings, keywords, numbers, functions)
      const tokenRe = /(\/\/[^\n]*|--[^\n]*|#[^\n]*|\/\*[\s\S]*?\*\/|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`|\b(?:function|local|return|if|then|else|elseif|end|for|in|do|while|repeat|until|break|and|or|not|nil|true|false|const|let|var|async|await|import|export|from|default|class|extends|new|try|catch|finally|throw|def|elif|pass|with|as|lambda|yield|pub|fn|struct|enum|impl|trait|match|mut|type|interface|SELECT|FROM|WHERE|JOIN|INSERT|UPDATE|DELETE|CREATE|TABLE|INDEX|ORDER|GROUP|BY|LIMIT)\b|\b\d+(?:\.\d+)?\b|\b([A-Za-z_][A-Za-z0-9_]*)(?=\s*\())/g;
      let out = "";
      let lastIdx = 0;
      let m;
      while ((m = tokenRe.exec(code)) !== null) {
        if (m.index > lastIdx) out += escapeHtml(code.slice(lastIdx, m.index));
        const tok = m[0];
        let cls = "tok-var";
        if (tok.startsWith("//") || tok.startsWith("--") || tok.startsWith("#") || tok.startsWith("/*")) cls = "tok-comment";
        else if (tok.startsWith('"') || tok.startsWith("'") || tok.startsWith("`")) cls = "tok-str";
        else if (/^\d/.test(tok)) cls = "tok-num";
        else if (m[1]) cls = "tok-fn";
        else cls = "tok-kw";
        out += `<span class="${cls}">${escapeHtml(tok)}</span>`;
        lastIdx = tokenRe.lastIndex;
      }
      if (lastIdx < code.length) out += escapeHtml(code.slice(lastIdx));
      return out;
    }

    function highlightCode(code, lang) {
      const cleanLang = (lang || "").trim().toLowerCase();
      if (cleanLang === "mermaid" || cleanLang === "mmd") {
        return highlightMermaidSource(code);
      }
      if (window.hljs) {
        try {
          if (cleanLang && hljs.getLanguage(cleanLang)) {
            return hljs.highlight(code, { language: cleanLang, ignoreIllegals: true }).value;
          }
          const auto = hljs.highlightAuto(code);
          if (auto && auto.value) return auto.value;
        } catch (_) {}
      }
      return fallbackHighlight(code, cleanLang);
    }

    function copyCodeBlock(btn) {
      const codeEl = btn.closest(".code-block")?.querySelector("code");
      if (!codeEl) return;
      const text = codeEl.textContent || "";
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(text).then(() => {
          btn.textContent = "Copied";
          setTimeout(() => { btn.textContent = "Copy"; }, 1200);
        }).catch(() => {});
      }
    }

    function syncBranchSelector(branches, activeBase) {
      const sel = document.getElementById("diff-base-select");
      if (!sel || !Array.isArray(branches)) return;
      const list = branches.slice();
      if (activeBase && !list.includes(activeBase)) list.unshift(activeBase);
      const curOpts = Array.from(sel.options).map(o => o.value).join("|");
      const nextOpts = list.join("|");
      if (curOpts !== nextOpts) {
        sel.innerHTML = list.map((b) => `<option value="${escapeHtml(b)}">vs ${escapeHtml(b)}</option>`).join("");
      }
      if (activeBase) sel.value = activeBase;
    }

    async function changeDiffBase(ref) {
      if (!ref) return;
      try {
        await fetch("/api/diff_base?ref=" + encodeURIComponent(ref), { method: "POST", cache: "no-store" });
        lastKey = "";
        await poll();
      } catch (_) {}
    }

    function toggleChangesOnly() {
      changesOnlyMode = !changesOnlyMode;
      document.getElementById("btn-changes-only").classList.toggle("active", changesOnlyMode);
      applyChangesOnlyView(lastChangedSections, lastDiffBase);
    }

    function applyChangesOnlyView(changedSections, baseRef) {
      const content = document.getElementById("content");
      const banner = document.getElementById("changes-focus-banner");
      if (!content || !banner) return;

      const changedTitles = new Set((changedSections || []).map(s => (s.title || "").trim().toLowerCase()));
      const children = Array.from(content.children);
      let currentChanged = false;
      let hasAnyHeading = false;
      let hiddenSections = 0;
      let shownSections = 0;
      let firstChangedEl = null;

      children.forEach((node) => {
        const tag = node.tagName ? node.tagName.toLowerCase() : "";
        const isHeading = /^h[1-6]$/.test(tag);
        if (isHeading) {
          hasAnyHeading = true;
          const title = (node.textContent || "").trim().toLowerCase();
          currentChanged = changedTitles.has(title);
          if (currentChanged) {
            shownSections++;
            if (!firstChangedEl) firstChangedEl = node;
          } else {
            hiddenSections++;
          }
        }
        node.classList.toggle("section-changed", currentChanged && changedTitles.size > 0);
        if (changesOnlyMode && hasAnyHeading && changedTitles.size > 0) {
          node.classList.toggle("section-dimmed", !currentChanged);
        } else {
          node.classList.remove("section-dimmed");
        }
      });

      if (changesOnlyMode) {
        banner.classList.add("open");
        if (changedTitles.size === 0) {
          banner.innerHTML = `<span>No changed sections compared to <strong>${escapeHtml(baseRef || "HEAD")}</strong>.</span><button onclick="toggleChangesOnly()">Show All</button>`;
        } else {
          banner.innerHTML = `<span>Focusing <strong>${shownSections}</strong> changed section(s) vs <strong>${escapeHtml(baseRef || "HEAD")}</strong> (${hiddenSections} unchanged hidden)</span><button onclick="toggleChangesOnly()">Show All</button>`;
          if (firstChangedEl) firstChangedEl.scrollIntoView({ behavior: "smooth", block: "start" });
        }
      } else {
        banner.classList.remove("open");
      }
    }

    const VALID_LAYOUTS = new Set(["centered", "wide", "full"]);
    const LAYOUT_STORAGE_KEY = "super-markdown-layout";
    const LAYOUT_SERVER_STORAGE_KEY = "super-markdown-layout-server";
    const TOC_WIDTH_STORAGE_KEY = "super-markdown-toc-width";
    const DEFAULT_TOC_WIDTH = 240;
    let currentLayout = normalizeLayout(document.body.dataset.defaultLayout || "centered");
    let lastServerLayout = null;
    let mermaidRefitTimer = null;

    function normalizeLayout(mode) {
      const m = String(mode || "").trim().toLowerCase();
      if (m === "center" || m === "centered" || m === "default") return "centered";
      if (m === "wide") return "wide";
      if (m === "full" || m === "fullscreen" || m === "full-width" || m === "full_width") return "full";
      return "centered";
    }

    function readStorage(key) {
      try { return window.localStorage ? window.localStorage.getItem(key) : null; } catch (_) { return null; }
    }

    function writeStorage(key, val) {
      try { if (window.localStorage) window.localStorage.setItem(key, val); } catch (_) {}
    }

    function refitAllMermaidDiagrams() {
      document.querySelectorAll(".mermaid-wrap").forEach((wrap) => {
        if (typeof wrap._refitMermaid === "function" && !wrap.dataset.manualZoom) {
          wrap._refitMermaid();
        }
      });
    }

    function scheduleMermaidRefit() {
      if (mermaidRefitTimer) clearTimeout(mermaidRefitTimer);
      requestAnimationFrame(() => refitAllMermaidDiagrams());
      mermaidRefitTimer = setTimeout(() => refitAllMermaidDiagrams(), 180);
    }

    function applyLayout(mode) {
      const next = normalizeLayout(mode);
      currentLayout = next;
      document.body.classList.remove("layout-centered", "layout-wide", "layout-full", "wide");
      document.body.classList.add("layout-" + next);
      if (next === "full") document.body.classList.add("wide");
      document.querySelectorAll("#layout-switch button[data-layout]").forEach((btn) => {
        const isActive = btn.dataset.layout === next;
        btn.classList.toggle("active", isActive);
        btn.setAttribute("aria-pressed", isActive ? "true" : "false");
      });
      scheduleMermaidRefit();
      return next;
    }

    function setLayout(mode, opts) {
      const options = opts || {};
      const next = applyLayout(mode);
      if (options.save !== false) {
        writeStorage(LAYOUT_STORAGE_KEY, next);
      }
      if (options.persistToServer !== false) {
        lastServerLayout = next;
        fetch("/api/layout?mode=" + encodeURIComponent(next), { method: "POST", cache: "no-store" }).catch(() => {});
      }
      return next;
    }

    function syncLayoutFromServer(serverLayoutRaw) {
      if (!serverLayoutRaw) return;
      const serverLayout = normalizeLayout(serverLayoutRaw);
      if (lastServerLayout === null) {
        const savedUser = readStorage(LAYOUT_STORAGE_KEY);
        const savedServer = readStorage(LAYOUT_SERVER_STORAGE_KEY);
        if (!savedUser || !VALID_LAYOUTS.has(savedUser)) {
          applyLayout(serverLayout);
          writeStorage(LAYOUT_SERVER_STORAGE_KEY, serverLayout);
        } else if (savedServer && savedServer !== serverLayout) {
          applyLayout(serverLayout);
          writeStorage(LAYOUT_STORAGE_KEY, serverLayout);
          writeStorage(LAYOUT_SERVER_STORAGE_KEY, serverLayout);
        } else {
          applyLayout(savedUser);
          writeStorage(LAYOUT_SERVER_STORAGE_KEY, serverLayout);
        }
        lastServerLayout = serverLayout;
      } else if (serverLayout !== lastServerLayout) {
        lastServerLayout = serverLayout;
        applyLayout(serverLayout);
        writeStorage(LAYOUT_STORAGE_KEY, serverLayout);
        writeStorage(LAYOUT_SERVER_STORAGE_KEY, serverLayout);
      }
    }

    let tocFocusedIndex = -1;

    function highlightTocText(rawText, tokens) {
      if (!tokens || tokens.length === 0) return escapeHtml(rawText);
      const pattern = tokens.map((t) => escapeRegex(t)).join("|");
      if (!pattern) return escapeHtml(rawText);
      const re = new RegExp(`(${pattern})`, "gi");
      return String(rawText).split(re).map((part, idx) => (
        idx % 2 === 1 ? `<mark class="toc-match">${escapeHtml(part)}</mark>` : escapeHtml(part)
      )).join("");
    }

    function getVisibleTocLinks() {
      const listEl = document.getElementById("toc-list");
      if (!listEl) return [];
      return Array.from(listEl.querySelectorAll("a")).filter((a) => !a.classList.contains("toc-hidden"));
    }

    function updateTocFocus(nextIndex) {
      const visible = getVisibleTocLinks();
      const listEl = document.getElementById("toc-list");
      if (listEl) {
        listEl.querySelectorAll("a.toc-focused").forEach((a) => a.classList.remove("toc-focused"));
      }
      if (visible.length === 0 || nextIndex < 0) {
        tocFocusedIndex = -1;
        return null;
      }
      const clamped = ((nextIndex % visible.length) + visible.length) % visible.length;
      tocFocusedIndex = clamped;
      const target = visible[clamped];
      target.classList.add("toc-focused");
      if (typeof target.scrollIntoView === "function") {
        target.scrollIntoView({ block: "nearest" });
      }
      return target;
    }

    function jumpToTocLink(link) {
      if (!link) return;
      const href = link.getAttribute("href") || "";
      if (href.startsWith("#")) {
        const target = document.getElementById(href.slice(1));
        if (target && typeof target.scrollIntoView === "function") {
          target.scrollIntoView({ behavior: "smooth", block: "start" });
        }
      }
    }

    function filterToc(rawQuery) {
      const input = document.getElementById("toc-filter");
      const listEl = document.getElementById("toc-list");
      const countEl = document.getElementById("toc-filter-count");
      const clearBtn = document.getElementById("toc-filter-clear");
      const emptyEl = document.getElementById("toc-empty");
      if (!listEl) return { visible: 0, total: 0 };

      const q = rawQuery !== undefined ? String(rawQuery) : (input ? input.value : "");
      if (input && rawQuery !== undefined && input.value !== q) {
        input.value = q;
      }
      const tokens = q.trim().toLowerCase().split(/\s+/).filter(Boolean);
      const links = Array.from(listEl.querySelectorAll("a"));
      let visible = 0;

      links.forEach((a) => {
        const rawTitle = a.dataset.title || a.textContent || "";
        const lower = rawTitle.toLowerCase();
        const match = tokens.length === 0 || tokens.every((tok) => lower.includes(tok));
        a.classList.toggle("toc-hidden", !match);
        a.innerHTML = match ? highlightTocText(rawTitle, tokens) : escapeHtml(rawTitle);
        if (match) visible++;
      });

      const hasQuery = tokens.length > 0;
      if (countEl) {
        countEl.textContent = hasQuery ? `${visible}/${links.length}` : "";
        countEl.classList.toggle("visible", hasQuery);
      }
      if (clearBtn) {
        clearBtn.classList.toggle("visible", hasQuery);
      }
      if (emptyEl) {
        emptyEl.classList.toggle("visible", hasQuery && links.length > 0 && visible === 0);
      }
      updateTocFocus(hasQuery && visible > 0 ? 0 : -1);
      return { visible, total: links.length };
    }

    function clearTocFilter() {
      const input = document.getElementById("toc-filter");
      if (input) {
        input.value = "";
        if (typeof input.focus === "function") input.focus();
      }
      return filterToc("");
    }

    (function setupTocFilter() {
      const input = document.getElementById("toc-filter");
      if (!input) return;
      input.addEventListener("input", () => filterToc(input.value));
      input.addEventListener("keydown", (e) => {
        if (e.key === "ArrowDown") {
          e.preventDefault();
          updateTocFocus(tocFocusedIndex < 0 ? 0 : tocFocusedIndex + 1);
        } else if (e.key === "ArrowUp") {
          e.preventDefault();
          const vis = getVisibleTocLinks();
          updateTocFocus(tocFocusedIndex < 0 ? vis.length - 1 : tocFocusedIndex - 1);
        } else if (e.key === "Enter") {
          e.preventDefault();
          const vis = getVisibleTocLinks();
          const target = (tocFocusedIndex >= 0 && vis[tocFocusedIndex]) ? vis[tocFocusedIndex] : vis[0];
          jumpToTocLink(target);
        } else if (e.key === "Escape") {
          e.preventDefault();
          if (input.value) {
            clearTocFilter();
          } else if (typeof input.blur === "function") {
            input.blur();
          }
        }
      });
    })();

    function toggleToc() {
      const el = document.getElementById("toc-sidebar");
      el.classList.toggle("open");
      const isOpen = el.classList.contains("open");
      document.getElementById("btn-toc").classList.toggle("active", isOpen);
      if (isOpen) {
        const filterInput = document.getElementById("toc-filter");
        if (filterInput && typeof filterInput.focus === "function") {
          requestAnimationFrame(() => filterInput.focus());
        }
      }
      scheduleMermaidRefit();
    }
    function toggleSync() {
      syncEnabled = !syncEnabled;
      document.getElementById("btn-sync").classList.toggle("active", syncEnabled);
    }
    function toggleSerif() {
      document.body.classList.toggle("serif");
      document.getElementById("btn-serif").classList.toggle("active", document.body.classList.contains("serif"));
    }
    function toggleWide() {
      return setLayout(currentLayout === "full" ? "centered" : "full");
    }

    (function initLayout() {
      const defaultLayout = normalizeLayout(document.body.dataset.defaultLayout || "centered");
      const savedUser = readStorage(LAYOUT_STORAGE_KEY);
      const savedServer = readStorage(LAYOUT_SERVER_STORAGE_KEY);
      if (savedUser && VALID_LAYOUTS.has(savedUser) && (!savedServer || savedServer === defaultLayout)) {
        applyLayout(savedUser);
      } else {
        applyLayout(defaultLayout);
      }
      window.addEventListener("resize", scheduleMermaidRefit);
    })();

    function clampTocWidth(px) {
      const n = Number(px);
      if (!Number.isFinite(n)) return DEFAULT_TOC_WIDTH;
      const vw = window.innerWidth || 1280;
      const maxW = Math.max(240, Math.min(680, Math.floor(vw * 0.55)));
      return Math.max(160, Math.min(maxW, Math.round(n)));
    }

    function setTocWidth(px, opts) {
      const options = opts || {};
      const w = clampTocWidth(px);
      document.documentElement.style.setProperty("--toc-width", w + "px");
      const tocEl = document.getElementById("toc-sidebar");
      if (tocEl) tocEl.style.width = w + "px";
      const resizer = document.getElementById("toc-resizer");
      if (resizer) {
        resizer.setAttribute("aria-valuemin", "160");
        resizer.setAttribute("aria-valuemax", "680");
        resizer.setAttribute("aria-valuenow", String(w));
      }
      if (options.save !== false) {
        writeStorage(TOC_WIDTH_STORAGE_KEY, String(w));
      }
      if (options.refit !== false) {
        scheduleMermaidRefit();
      }
      return w;
    }

    (function setupTocResizer() {
      const tocEl = document.getElementById("toc-sidebar");
      const resizer = document.getElementById("toc-resizer");
      const savedW = readStorage(TOC_WIDTH_STORAGE_KEY);
      if (savedW) {
        setTocWidth(parseInt(savedW, 10), { save: false, refit: false });
      }
      if (!tocEl || !resizer) return;

      let dragging = false;
      let startX = 0;
      let startW = DEFAULT_TOC_WIDTH;

      const startDrag = (clientX) => {
        dragging = true;
        startX = clientX;
        startW = tocEl.getBoundingClientRect().width || parseInt(tocEl.style.width, 10) || DEFAULT_TOC_WIDTH;
        document.body.classList.add("resizing-toc");
        resizer.classList.add("dragging");
      };

      const onMove = (clientX) => {
        if (!dragging) return;
        setTocWidth(startW + (clientX - startX), { save: false });
      };

      const endDrag = () => {
        if (!dragging) return;
        dragging = false;
        document.body.classList.remove("resizing-toc");
        resizer.classList.remove("dragging");
        const finalW = tocEl.getBoundingClientRect().width || parseInt(tocEl.style.width, 10) || DEFAULT_TOC_WIDTH;
        setTocWidth(finalW, { save: true, refit: true });
      };

      resizer.addEventListener("mousedown", (e) => {
        if (e.button !== 0) return;
        e.preventDefault();
        startDrag(e.clientX);
      });
      window.addEventListener("mousemove", (e) => onMove(e.clientX));
      window.addEventListener("mouseup", endDrag);

      resizer.addEventListener("touchstart", (e) => {
        if (!e.touches || !e.touches[0]) return;
        e.preventDefault();
        startDrag(e.touches[0].clientX);
      }, { passive: false });
      window.addEventListener("touchmove", (e) => {
        if (!dragging || !e.touches || !e.touches[0]) return;
        onMove(e.touches[0].clientX);
      }, { passive: true });
      window.addEventListener("touchend", endDrag);

      resizer.addEventListener("dblclick", () => {
        setTocWidth(DEFAULT_TOC_WIDTH, { save: true, refit: true });
      });

      resizer.addEventListener("keydown", (e) => {
        const cur = parseInt(tocEl.style.width, 10) || tocEl.getBoundingClientRect().width || DEFAULT_TOC_WIDTH;
        if (e.key === "ArrowRight") {
          e.preventDefault();
          setTocWidth(cur + 16, { save: true, refit: true });
        } else if (e.key === "ArrowLeft") {
          e.preventDefault();
          setTocWidth(cur - 16, { save: true, refit: true });
        } else if (e.key === "Home" || e.key === "0") {
          e.preventDefault();
          setTocWidth(DEFAULT_TOC_WIDTH, { save: true, refit: true });
        }
      });
    })();
    function navigateAddressBar(e) {
      if (e) e.preventDefault();
      const input = document.getElementById("addr-bar");
      if (!input) return;
      const raw = input.value.trim();
      if (!raw) return;
      let target = raw;
      if (!/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(raw)) {
        if (/^(localhost|127\.0\.0\.1|\d+\.\d+\.\d+\.\d+)/.test(raw)) {
          target = "http://" + raw;
        } else if (!/\s/.test(raw) && raw.includes(".")) {
          target = "https://" + raw;
        } else {
          target = "https://duckduckgo.com/?q=" + encodeURIComponent(raw);
        }
      }
      window.location.href = target;
    }
    async function closePreview() {
      try {
        await fetch("/api/close", { method: "POST", cache: "no-store" });
      } catch (_) {}
      try { window.close(); } catch (_) {}
    }

    function getIntrinsicSize(el) {
      if (!el) return { w: 800, h: 450 };
      if (el.dataset.baseWidth && el.dataset.baseHeight) {
        return { w: parseFloat(el.dataset.baseWidth), h: parseFloat(el.dataset.baseHeight) };
      }
      if (el.tagName && el.tagName.toLowerCase() === "svg") {
        let w = 0, h = 0;
        const vb = el.getAttribute("viewBox");
        if (vb) {
          const parts = vb.trim().split(/[\s,]+/).map(Number);
          if (parts.length === 4 && parts[2] > 0 && parts[3] > 0) {
            w = parts[2];
            h = parts[3];
          }
        }
        if (!(w > 0 && h > 0)) {
          try {
            const box = el.getBBox();
            if (box && box.width > 0 && box.height > 0) {
              w = box.width;
              h = box.height;
              if (!vb) el.setAttribute("viewBox", `${box.x} ${box.y} ${box.width} ${box.height}`);
            }
          } catch (_) {}
        }
        if (!(w > 0 && h > 0)) {
          const rect = el.getBoundingClientRect();
          w = rect.width || 800;
          h = rect.height || 450;
        }
        el.dataset.baseWidth = String(w);
        el.dataset.baseHeight = String(h);
        return { w, h };
      }
      const w = el.naturalWidth || el.getBoundingClientRect().width || 800;
      const h = el.naturalHeight || el.getBoundingClientRect().height || 450;
      el.dataset.baseWidth = String(w);
      el.dataset.baseHeight = String(h);
      return { w, h };
    }

    function prepareSvg(svg) {
      if (!svg) return { w: 800, h: 450 };
      const size = getIntrinsicSize(svg);
      if (!svg.getAttribute("viewBox")) {
        svg.setAttribute("viewBox", `0 0 ${size.w} ${size.h}`);
      }
      svg.setAttribute("preserveAspectRatio", "xMidYMid meet");
      svg.removeAttribute("width");
      svg.removeAttribute("height");
      svg.style.maxWidth = "none";
      svg.style.minWidth = "0";
      svg.style.maxHeight = "none";
      svg.style.transform = "";
      return size;
    }

    function escapeRegex(s) {
      return String(s).replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    }

    // Rewrite root & descendant IDs inside an <svg> so all Mermaid <style> selectors
    // (#old-id ...) and <defs>/<marker> url(#...) references remain intact and collision-free.
    function scopeSvgIds(svgEl, newRootId) {
      if (!svgEl) return svgEl;
      const oldRootId = svgEl.getAttribute("id");
      svgEl.setAttribute("id", newRootId);

      const idMap = new Map();
      svgEl.querySelectorAll("[id]").forEach((el) => {
        const oldId = el.getAttribute("id");
        if (!oldId) return;
        const nextId = `${newRootId}__${oldId}`;
        idMap.set(oldId, nextId);
        el.setAttribute("id", nextId);
      });

      const rewriteUrlRefs = (val) => {
        if (!val || !val.includes("#")) return val;
        return val.replace(/url\(\s*(["']?)#([^)"']+)\1\s*\)/g, (m, q, refId) => {
          const mapped = idMap.get(refId);
          return mapped ? `url(${q}#${mapped}${q})` : m;
        });
      };

      svgEl.querySelectorAll("style").forEach((styleEl) => {
        let css = styleEl.textContent || "";
        if (oldRootId) {
          const rootRe = new RegExp(`#${escapeRegex(oldRootId)}(?=[{\\s.:,>~+\\[#\\)]|$)`, "g");
          css = css.replace(rootRe, `#${newRootId}`);
        }
        if (idMap.size > 0) {
          css = rewriteUrlRefs(css);
        }
        styleEl.textContent = css;
      });

      if (idMap.size > 0) {
        const allNodes = [svgEl, ...svgEl.querySelectorAll("*")];
        allNodes.forEach((el) => {
          if (!el.attributes) return;
          for (const attr of Array.from(el.attributes)) {
            const name = attr.name;
            const val = attr.value;
            if (!val) continue;
            if ((name === "href" || name === "xlink:href") && val.startsWith("#")) {
              const mapped = idMap.get(val.slice(1));
              if (mapped) el.setAttribute(name, "#" + mapped);
            } else if (val.includes("url(")) {
              const nextVal = rewriteUrlRefs(val);
              if (nextVal !== val) el.setAttribute(name, nextVal);
            }
          }
        });
      }
      return svgEl;
    }

    function cloneSvgWithScopedIds(sourceSvg) {
      const clone = sourceSvg.cloneNode(true);
      scopeSvgIds(clone, "modal-svg-" + (++diagramIdx));
      if (sourceSvg.dataset.baseWidth && sourceSvg.dataset.baseHeight) {
        clone.dataset.baseWidth = sourceSvg.dataset.baseWidth;
        clone.dataset.baseHeight = sourceSvg.dataset.baseHeight;
      }
      prepareSvg(clone);
      return clone;
    }

    function downloadSvgElement(svgEl, nameHint) {
      if (!svgEl || !svgEl.tagName || svgEl.tagName.toLowerCase() !== "svg") return;
      const exportClone = svgEl.cloneNode(true);
      const { w, h } = getIntrinsicSize(svgEl);
      exportClone.setAttribute("xmlns", "http://www.w3.org/2000/svg");
      exportClone.setAttribute("xmlns:xlink", "http://www.w3.org/1999/xlink");
      exportClone.setAttribute("width", String(Math.round(w)));
      exportClone.setAttribute("height", String(Math.round(h)));
      exportClone.style.width = "";
      exportClone.style.height = "";
      const serializer = new XMLSerializer();
      const svgText = '<?xml version="1.0" encoding="UTF-8"?>\n' + serializer.serializeToString(exportClone);
      const blob = new Blob([svgText], { type: "image/svg+xml;charset=utf-8" });
      const blobUrl = URL.createObjectURL(blob);
      const a = document.createElement("a");
      a.href = blobUrl;
      a.download = (nameHint || "mermaid-diagram") + ".svg";
      document.body.appendChild(a);
      a.click();
      a.remove();
      setTimeout(() => URL.revokeObjectURL(blobUrl), 1000);
    }

    function downloadModalSvg() {
      const el = getModalTarget();
      if (el && el.tagName && el.tagName.toLowerCase() === "svg") {
        downloadSvgElement(el, "mermaid-diagram");
      }
    }

    function applyElementZoom(el, zoom) {
      const { w, h } = getIntrinsicSize(el);
      el.style.maxWidth = "none";
      el.style.maxHeight = "none";
      el.style.width = `${Math.max(40, Math.round(w * zoom))}px`;
      el.style.height = `${Math.max(40, Math.round(h * zoom))}px`;
    }

    function computeFitZoom(baseW, baseH, availW, availH, maxAutoZoom) {
      const zw = availW / Math.max(1, baseW);
      const zh = availH / Math.max(1, baseH);
      return Math.max(0.25, Math.min(maxAutoZoom || 4.0, Math.min(zw, zh)));
    }

    function getModalTarget() {
      return document.querySelector("#modal-stage svg, #modal-stage img");
    }

    function applyModalZoom(preserveCenter) {
      const el = getModalTarget();
      const inner = document.getElementById("modal-inner");
      if (!el || !inner) return;
      let cxRatio = 0.5, cyRatio = 0.5;
      if (preserveCenter && inner.scrollWidth > 0 && inner.scrollHeight > 0) {
        cxRatio = (inner.scrollLeft + inner.clientWidth / 2) / inner.scrollWidth;
        cyRatio = (inner.scrollTop + inner.clientHeight / 2) / inner.scrollHeight;
      }
      applyElementZoom(el, modalZoom);
      const lbl = document.getElementById("modal-zoom-label");
      if (lbl) lbl.textContent = `${Math.round(modalZoom * 100)}%`;
      if (preserveCenter) {
        inner.scrollLeft = Math.max(0, cxRatio * inner.scrollWidth - inner.clientWidth / 2);
        inner.scrollTop = Math.max(0, cyRatio * inner.scrollHeight - inner.clientHeight / 2);
      }
    }

    function zoomModal(factor) {
      modalZoom = Math.max(0.25, Math.min(10.0, modalZoom * factor));
      applyModalZoom(true);
    }

    function fitModalZoom() {
      const el = getModalTarget();
      const inner = document.getElementById("modal-inner");
      if (!el || !inner) return;
      const { w, h } = getIntrinsicSize(el);
      const availW = Math.max(200, inner.clientWidth - 64);
      const availH = Math.max(200, inner.clientHeight - 64);
      modalZoom = computeFitZoom(w, h, availW, availH, 3.5);
      applyModalZoom(false);
    }

    function resetModalZoom() {
      modalZoom = 1.0;
      applyModalZoom(true);
    }

    function openModalWithElement(sourceEl) {
      const modal = document.getElementById("modal");
      const stage = document.getElementById("modal-stage");
      const dlBtn = document.getElementById("modal-download-svg");
      if (!sourceEl || !modal || !stage) return;
      stage.innerHTML = "";
      let clone;
      const isSvg = sourceEl.tagName && sourceEl.tagName.toLowerCase() === "svg";
      if (isSvg) {
        clone = cloneSvgWithScopedIds(sourceEl);
      } else {
        clone = sourceEl.cloneNode(true);
        clone.style.margin = "0";
        clone.style.cursor = "inherit";
        getIntrinsicSize(clone);
      }
      if (dlBtn) dlBtn.style.display = isSvg ? "" : "none";
      stage.appendChild(clone);
      modal.classList.add("open");
      fitModalZoom();
    }

    // Drag-to-pan & Ctrl/Cmd+Wheel zoom inside modal
    (function setupModalInteractions() {
      const inner = document.getElementById("modal-inner");
      if (!inner) return;
      let dragging = false, startX = 0, startY = 0, startLeft = 0, startTop = 0;
      inner.addEventListener("mousedown", (e) => {
        if (e.button !== 0) return;
        dragging = true;
        startX = e.clientX;
        startY = e.clientY;
        startLeft = inner.scrollLeft;
        startTop = inner.scrollTop;
        inner.classList.add("dragging");
      });
      window.addEventListener("mousemove", (e) => {
        if (!dragging) return;
        inner.scrollLeft = startLeft - (e.clientX - startX);
        inner.scrollTop = startTop - (e.clientY - startY);
      });
      window.addEventListener("mouseup", () => {
        if (!dragging) return;
        dragging = false;
        inner.classList.remove("dragging");
      });
      inner.addEventListener("wheel", (e) => {
        if (e.ctrlKey || e.metaKey) {
          e.preventDefault();
          zoomModal(e.deltaY < 0 ? 1.15 : 1 / 1.15);
        }
      }, { passive: false });
    })();

    function applyTheme(t) {
      const next = normalizeTheme(t);
      currentTheme = next;
      document.body.dataset.theme = next;
      document.body.classList.toggle("light", isLightTheme(next));
      const sel = document.getElementById("theme-select");
      if (sel && sel.value !== next) sel.value = next;
      initMermaid(next);
      return next;
    }
    function setTheme(name, opts) {
      const options = opts || {};
      const next = applyTheme(name);
      userTheme = next;
      if (options.save !== false) {
        writeStorage(THEME_STORAGE_KEY, next);
      }
      if (options.persistToServer !== false) {
        lastServerTheme = next;
        fetch("/api/theme?name=" + encodeURIComponent(next), { method: "POST", cache: "no-store" }).catch(() => {});
      }
      if (options.rerender !== false) {
        lastKey = "";
        poll();
      }
      return next;
    }
    function syncThemeFromServer(serverThemeRaw) {
      if (!serverThemeRaw) return currentTheme;
      const serverTheme = normalizeTheme(serverThemeRaw);
      if (lastServerTheme === null) {
        const savedUser = readStorage(THEME_STORAGE_KEY);
        const savedServer = readStorage(THEME_SERVER_STORAGE_KEY);
        if (!savedUser || !VALID_THEMES.has(savedUser)) {
          applyTheme(serverTheme);
          writeStorage(THEME_SERVER_STORAGE_KEY, serverTheme);
        } else if (savedServer && savedServer !== serverTheme) {
          userTheme = serverTheme;
          applyTheme(serverTheme);
          writeStorage(THEME_STORAGE_KEY, serverTheme);
          writeStorage(THEME_SERVER_STORAGE_KEY, serverTheme);
        } else {
          userTheme = savedUser;
          applyTheme(savedUser);
          writeStorage(THEME_SERVER_STORAGE_KEY, serverTheme);
        }
        lastServerTheme = serverTheme;
      } else if (serverTheme !== lastServerTheme) {
        lastServerTheme = serverTheme;
        userTheme = serverTheme;
        applyTheme(serverTheme);
        writeStorage(THEME_STORAGE_KEY, serverTheme);
        writeStorage(THEME_SERVER_STORAGE_KEY, serverTheme);
      }
      return currentTheme;
    }
    function toggleTheme() {
      const idx = THEME_ORDER.indexOf(currentTheme);
      const next = THEME_ORDER[(idx + 1) % THEME_ORDER.length];
      return setTheme(next);
    }

    (function initTheme() {
      const defaultTheme = normalizeTheme(document.body.dataset.defaultTheme || "dark");
      const savedUser = readStorage(THEME_STORAGE_KEY);
      const savedServer = readStorage(THEME_SERVER_STORAGE_KEY);
      if (savedUser && VALID_THEMES.has(savedUser) && (!savedServer || savedServer === defaultTheme)) {
        userTheme = savedUser;
        applyTheme(savedUser);
      } else {
        applyTheme(defaultTheme);
      }
    })();
    function toggleDiff() {
      document.getElementById("diff-panel").classList.toggle("open");
    }
    function closeModal() {
      document.getElementById("modal").classList.remove("open");
    }
    document.addEventListener("keydown", (e) => {
      const modal = document.getElementById("modal");
      if (!modal || !modal.classList.contains("open")) return;
      if (e.key === "Escape") closeModal();
      else if (e.key === "+" || e.key === "=") { e.preventDefault(); zoomModal(1.25); }
      else if (e.key === "-" || e.key === "_") { e.preventDefault(); zoomModal(1 / 1.25); }
      else if (e.key === "0") { e.preventDefault(); resetModalZoom(); }
      else if (e.key === "f" || e.key === "F") { e.preventDefault(); fitModalZoom(); }
    });

    function escapeHtml(s) {
      return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
    }

    function renderDiffPanel(stats, hunks, baseRef) {
      const refLabel = baseRef || "HEAD";
      const badges = document.getElementById("diff-badges");
      const total = (stats.added || 0) + (stats.modified || 0) + (stats.deleted || 0);
      badges.innerHTML = total > 0
        ? `<span class="badge b-add">+${stats.added}</span> <span class="badge b-mod">~${stats.modified}</span> <span class="badge b-del">-${stats.deleted}</span>`
        : `<span style="color:var(--muted)">In sync with ${escapeHtml(refLabel)}</span>`;

      const panel = document.getElementById("diff-panel");
      if (!hunks || hunks.length === 0) {
        panel.innerHTML = `<div style="color:var(--muted)">No changes compared to ${escapeHtml(refLabel)}.</div>`;
        return;
      }
      panel.innerHTML = `<div style="font-weight:600;margin-bottom:8px;">Changes vs ${escapeHtml(refLabel)}</div>` + hunks.map((h, i) => {
        const dels = (h.old_lines || []).map(l => `<div class="diff-line diff-del">- ${escapeHtml(l)}</div>`).join("");
        const adds = (h.new_lines || []).map(l => `<div class="diff-line diff-add">+ ${escapeHtml(l)}</div>`).join("");
        return `<div class="diff-hunk"><div style="color:var(--muted);margin-bottom:4px;">Hunk #${i + 1} (${h.type}) at line ${h.start_line}</div>${dels}${adds}</div>`;
      }).join("");
    }

    async function renderMarkdown(md) {
      const myToken = ++renderToken;
      const el = document.getElementById("content");
      if (!window.marked) {
        el.innerHTML = `<pre>${escapeHtml(md)}</pre>`;
        return;
      }
      const renderer = new marked.Renderer();
      renderer.code = function(tokenOrCode, lang) {
        const text = typeof tokenOrCode === "object" ? tokenOrCode.text : tokenOrCode;
        const language = typeof tokenOrCode === "object" ? (tokenOrCode.lang || "") : (lang || "");
        const cleanLang = language.trim().toLowerCase();
        if (cleanLang === "mermaid") {
          const id = "mmd-" + (++diagramIdx);
          return `<div class="mermaid-wrap" data-mermaid-id="${id}"><div class="mermaid-viewport"><div class="sm-mermaid" id="${id}">${escapeHtml(text)}</div></div></div>`;
        }
        const highlighted = highlightCode(text, cleanLang);
        const langLabel = cleanLang || "code";
        return `<div class="code-block"><div class="code-block-header"><span class="code-lang-pill">${escapeHtml(langLabel)}</span><button onclick="copyCodeBlock(this)">Copy</button></div><pre><code class="hljs language-${escapeHtml(langLabel)}">${highlighted}</code></pre></div>`;
      };
      el.innerHTML = marked.parse(md, { renderer, gfm: true, breaks: false });

      // Style GitHub / Spec review callouts
      el.querySelectorAll("blockquote").forEach(bq => {
        const m = bq.textContent.trim().match(/^\[!([A-Z]+)\]/i);
        if (m) bq.classList.add("callout-" + m[1].toLowerCase());
      });

      // Populate Vellum-style TOC outline sidebar
      const tocListEl = document.getElementById("toc-list");
      const headings = el.querySelectorAll("h1, h2, h3, h4, h5, h6");
      if (tocListEl) {
        tocListEl.innerHTML = Array.from(headings).map((h, i) => {
          const id = "sec-" + i;
          h.id = id;
          const lvl = parseInt(h.tagName.slice(1), 10) || 1;
          const rawTitle = (h.textContent || "").trim();
          const escTitle = escapeHtml(rawTitle);
          return `<a href="#${id}" data-title="${escTitle}" title="${escTitle}" style="padding-left:${(lvl - 1) * 12 + 8}px">${escTitle}</a>`;
        }).join("");
        filterToc();
      }

      // Enable click-to-zoom on regular markdown images
      el.querySelectorAll("img").forEach((img) => {
        img.title = "Click to zoom";
        img.onclick = () => openModalWithElement(img);
      });

      // Render Mermaid diagrams as pure vector SVGs (client Mermaid.js with local mmdc SVG fallback)
      const nodes = el.querySelectorAll(".sm-mermaid");
      let mmdOrdinal = 0;
      for (const node of nodes) {
        if (myToken !== renderToken) return;
        mmdOrdinal++;
        const code = node.textContent;
        const viewport = node.parentElement;
        const wrap = viewport ? viewport.parentElement : null;
        if (!wrap || !viewport) continue;
        try {
          let svgMarkup = "";
          let svgEngine = "SVG";
          if (window.mermaid) {
            const rendered = await mermaid.render("svg-" + (++diagramIdx), code);
            svgMarkup = rendered && rendered.svg ? rendered.svg : "";
          } else {
            const curTheme = document.body.classList.contains("light") ? "light" : "dark";
            const res = await fetch("/api/mermaid.svg?theme=" + encodeURIComponent(curTheme), {
              method: "POST",
              headers: { "Content-Type": "text/plain; charset=utf-8" },
              body: code,
              cache: "no-store",
            });
            if (!res.ok) {
              throw new Error(await res.text() || "Mermaid SVG render failed");
            }
            svgMarkup = await res.text();
            svgEngine = "SVG (local mmdc)";
          }
          if (myToken !== renderToken) return;
          node.innerHTML = svgMarkup;
          const svgEl = node.querySelector("svg");
          if (!svgEl) continue;

          scopeSvgIds(svgEl, "svg-" + (++diagramIdx));
          const { w: baseW, h: baseH } = prepareSvg(svgEl);
          const availW = Math.max(320, viewport.clientWidth - 40);
          const maxInlineH = Math.max(520, Math.round(window.innerHeight * 0.72));
          let inlineZoom = computeFitZoom(baseW, baseH, availW, maxInlineH, 1.5);

          const toolbar = document.createElement("div");
          toolbar.className = "mermaid-toolbar";
          const left = document.createElement("div");
          left.className = "mermaid-toolbar-left";
          left.innerHTML = `<span class="mermaid-svg-badge">${escapeHtml(svgEngine)}</span><span>Diagram ${mmdOrdinal}</span>`;

          const actions = document.createElement("div");
          actions.className = "mermaid-toolbar-actions";
          const btnOut = document.createElement("button");
          btnOut.textContent = "−";
          btnOut.title = "Zoom out";
          const lbl = document.createElement("span");
          lbl.className = "zoom-pill";
          const btnIn = document.createElement("button");
          btnIn.textContent = "+";
          btnIn.title = "Zoom in";
          const btnFit = document.createElement("button");
          btnFit.textContent = "Fit";
          btnFit.title = "Fit to container";
          const btn100 = document.createElement("button");
          btn100.textContent = "100%";
          btn100.title = "Native 100% scale";
          const btnSaveSvg = document.createElement("button");
          btnSaveSvg.textContent = "↓ SVG";
          btnSaveSvg.title = "Download vector SVG";
          const btnSource = document.createElement("button");
          btnSource.textContent = "</> Source";
          btnSource.title = "Toggle color-highlighted Mermaid source code";
          const btnExpand = document.createElement("button");
          btnExpand.textContent = "⤢ Expand";
          btnExpand.title = "Open full-screen vector zoom & pan viewer";

          const srcDrawer = document.createElement("div");
          srcDrawer.className = "mermaid-source-drawer";
          srcDrawer.innerHTML = `<pre><code class="hljs language-mermaid">${highlightMermaidSource(code)}</code></pre>`;
          srcDrawer.onclick = (e) => e.stopPropagation();

          const setInlineZoom = (z) => {
            inlineZoom = Math.max(0.25, Math.min(8.0, z));
            applyElementZoom(svgEl, inlineZoom);
            lbl.textContent = `${Math.round(inlineZoom * 100)}%`;
          };

          const fitInlineDiagram = () => {
            const cw = Math.max(320, viewport.clientWidth - 40);
            setInlineZoom(computeFitZoom(baseW, baseH, cw, maxInlineH, 1.5));
          };
          wrap._refitMermaid = fitInlineDiagram;

          btnOut.onclick = (e) => { e.stopPropagation(); wrap.dataset.manualZoom = "1"; setInlineZoom(inlineZoom / 1.25); };
          btnIn.onclick = (e) => { e.stopPropagation(); wrap.dataset.manualZoom = "1"; setInlineZoom(inlineZoom * 1.25); };
          btnFit.onclick = (e) => {
            e.stopPropagation();
            delete wrap.dataset.manualZoom;
            fitInlineDiagram();
          };
          btn100.onclick = (e) => { e.stopPropagation(); wrap.dataset.manualZoom = "1"; setInlineZoom(1.0); };
          btnSaveSvg.onclick = (e) => { e.stopPropagation(); downloadSvgElement(svgEl, `diagram-${mmdOrdinal}`); };
          btnSource.onclick = (e) => {
            e.stopPropagation();
            srcDrawer.classList.toggle("open");
            btnSource.classList.toggle("active", srcDrawer.classList.contains("open"));
          };
          btnExpand.onclick = (e) => { e.stopPropagation(); openModalWithElement(svgEl); };
          toolbar.onclick = (e) => e.stopPropagation();
          actions.append(btnOut, lbl, btnIn, btnFit, btn100, btnSaveSvg, btnSource, btnExpand);
          toolbar.append(left, actions);
          wrap.insertBefore(toolbar, viewport);
          wrap.appendChild(srcDrawer);

          setInlineZoom(inlineZoom);
          viewport.onclick = () => openModalWithElement(svgEl);
        } catch (err) {
          if (myToken !== renderToken) return;
          node.innerHTML = `<pre style="color:var(--red);text-align:left;">Mermaid render error: ${escapeHtml(err.message || err)}</pre>`;
        }
      }
    }

    async function poll() {
      if (isPolling) return;
      isPolling = true;
      try {
        const res = await fetch("/api/state", { cache: "no-store" });
        if (!res.ok) return;
        const data = await res.json();
        const diffBase = data.diff_base || "HEAD";
        const diffCount = (data.diff_hunks || []).length;
        const activeTheme = syncThemeFromServer(data.theme);
        const key = `${data.filename}:${data.version}:${data.tick}:${activeTheme}:${diffBase}:${diffCount}`;
        syncBranchSelector(data.diff_branches || [], diffBase);
        syncLayoutFromServer(data.layout);
        if (key !== lastKey) {
          lastKey = key;
          lastDiffBase = diffBase;
          lastChangedSections = data.changed_sections || [];
          document.getElementById("filename").textContent = data.filename;
          document.title = data.filename + " — SuperMarkdown";
          applyTheme(activeTheme);
          renderDiffPanel(data.diff_stats || {}, data.diff_hunks || [], diffBase);
          await renderMarkdown(data.markdown || "");
          applyChangesOnlyView(lastChangedSections, diffBase);
        }
        if (syncEnabled && typeof data.cursor_line === "number" && data.cursor_line !== lastCursor) {
          lastCursor = data.cursor_line;
          const ratio = Math.max(0, Math.min(1, (data.cursor_line - 1) / Math.max(1, (data.total_lines || 1) - 1)));
          const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
          window.scrollTo({ top: Math.floor(ratio * maxScroll), behavior: "smooth" });
        }
      } catch (_) {
      } finally {
        isPolling = false;
      }
    }

    poll();
    setInterval(poll, 700);
  </script>
</body>
</html>]]

  return (tpl
    :gsub("{{BODY_CLASS}}", body_class)
    :gsub("{{DEFAULT_LAYOUT}}", default_layout)
    :gsub("{{DEFAULT_THEME}}", default_theme)
    :gsub("{{ACTIVE_CENTERED}}", default_layout == "centered" and "active" or "")
    :gsub("{{ACTIVE_WIDE}}", default_layout == "wide" and "active" or "")
    :gsub("{{ACTIVE_FULL}}", default_layout == "full" and "active" or ""))
end

local function http_response(status, content_type, body)
  return table.concat({
    "HTTP/1.1 " .. status,
    "Content-Type: " .. content_type .. "; charset=utf-8",
    "Content-Length: " .. tostring(#body),
    "Cache-Control: no-store",
    "Connection: close",
    "",
    body,
  }, "\r\n")
end

--- Start the live local HTTP preview server (or reuse if already running)
--- @param bufnr? number
--- @param opts? table { open_browser?: boolean, port?: number }
--- @return number|nil port, string|nil url
function M.start(bufnr, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}
  if opts.layout then
    M.set_layout(opts.layout, { silent = true })
  end
  if opts.theme then
    M.set_theme(opts.theme, { silent = true })
  end
  active_buf = bufnr
  active_version = active_version + 1

  -- Track buffer edits & switching between markdown buffers
  vim.api.nvim_clear_autocmds({ group = AUGROUP })
  vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost", "TextChanged", "InsertLeave" }, {
    group = AUGROUP,
    callback = function(ev)
      if not server then return end
      local b = ev.buf
      if vim.api.nvim_buf_is_valid(b) then
        local ft = vim.bo[b].filetype
        if ft == "markdown" or ft == "md" or ft == "markdown.mdx" then
          active_buf = b
          active_tick = vim.api.nvim_buf_get_changedtick(b)
          active_version = active_version + 1
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
    group = AUGROUP,
    callback = function(ev)
      if not server then return end
      if ev.buf == active_buf and vim.api.nvim_buf_is_valid(active_buf) then
        local ok_c, cur = pcall(vim.api.nvim_win_get_cursor, 0)
        if ok_c and cur then
          active_cursor_line = cur[1] or 1
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = AUGROUP,
    callback = function()
      M.stop(true)
    end,
  })

  local function resolve_open_mode()
    if opts.external then
      return "external"
    end
    if opts.in_nvim == true then
      return "nvim"
    end
    if opts.builtin or opts.open_in == "builtin" or opts.open_in == "pane" then
      return "builtin"
    end
    if opts.open_in then
      return opts.open_in
    end
    local web_cfg = (config.options and config.options.web_preview) or {}
    local mode = web_cfg.open_in or "external"
    if mode == "pane" then
      return "builtin"
    end
    if opts.in_nvim == false and mode == "nvim" then
      return "external"
    end
    return mode
  end

  local open_mode = resolve_open_mode()
  if opts.open_browser ~= false and open_mode == "builtin" then
    local preview_pane = require("super-markdown.preview_pane")
    preview_pane.open()
    return server_port, server_port and string.format("http://127.0.0.1:%d/", server_port) or nil
  end

  local function open_preview(url)
    if opts.open_browser == false then
      return
    end

    if open_mode == "nvim" then
      if M.open_in_terminal(url, opts) then
        return
      end
      vim.notify(
        "SuperMarkdown: 'carbonyl' not found for in-Neovim browser preview (install with 'npm i -g carbonyl'). Falling back to external browser.",
        vim.log.levels.WARN
      )
    end

    if opts.side_by_side then
      M.open_app_window(url)
    else
      M.open_url(url)
    end
  end

  if server and server_port then
    local url = string.format("http://127.0.0.1:%d/", server_port)
    open_preview(url)
    vim.notify("SuperMarkdown Web Preview running at " .. url, vim.log.levels.INFO)
    return server_port, url
  end

  local tcp = vim.uv.new_tcp()
  if not tcp then
    vim.notify("SuperMarkdown: Could not initialize libuv TCP server", vim.log.levels.ERROR)
    return nil, nil
  end

  local web_cfg = (config.options and config.options.web_preview) or {}
  local bind_port = opts.port or web_cfg.port or 0 -- 0 = OS picks an available port
  local ok_bind, bind_err = tcp:bind("127.0.0.1", bind_port)
  if not ok_bind then
    tcp:close()
    vim.notify("SuperMarkdown: Failed to bind web preview port: " .. tostring(bind_err), vim.log.levels.ERROR)
    return nil, nil
  end

  local sockname = tcp:getsockname()
  server_port = sockname and sockname.port or bind_port
  server = tcp

  tcp:listen(32, function(err)
    if err then return end
    local client = vim.uv.new_tcp()
    if not client then return end
    tcp:accept(client)
    local req_buf = ""
    local handled = false
    local function send_and_close(resp)
      pcall(function()
        client:write(resp, function()
          pcall(function() client:shutdown() end)
          pcall(function() client:close() end)
        end)
      end)
    end
    client:read_start(function(rerr, chunk)
      if rerr or not chunk then
        pcall(function() client:close() end)
        return
      end
      if handled then return end
      req_buf = req_buf .. chunk
      local header_end = req_buf:find("\r\n\r\n", 1, true)
      if not header_end then return end
      local header_block = req_buf:sub(1, header_end - 1)
      local content_len = tonumber(header_block:lower():match("content%-length:%s*(%d+)")) or 0
      local body_start = header_end + 4
      if #req_buf < body_start + content_len - 1 then
        return
      end
      handled = true
      local req_body = content_len > 0 and req_buf:sub(body_start, body_start + content_len - 1) or ""
      local raw_target = header_block:match("^%u+%s+([^%s]+)") or "/"
      local path, query = raw_target:match("^([^%?]+)%??(.*)$")
      path = path or "/"
      vim.schedule(function()
        if path == "/api/mermaid.svg" then
          local mmdc = require("super-markdown.mermaid.mmdc")
          local theme_q = url_decode((query or ""):match("theme=([^&]+)"))
          local theme = (theme_q == "light" or theme_q == "dark") and theme_q or (vim.o.background == "light" and "light" or "dark")
          if req_body == "" then
            send_and_close(http_response("400 Bad Request", "text/plain", "Empty Mermaid diagram"))
            return
          end
          mmdc.compile_svg(req_body, { theme = theme }, function(merr, res)
            if merr or not (res and res.svg and vim.fn.filereadable(res.svg) == 1) then
              send_and_close(http_response("500 Internal Server Error", "text/plain", tostring(merr or "SVG compilation failed")))
              return
            end
            local f = io.open(res.svg, "r")
            local svg_data = f and f:read("*a") or ""
            if f then f:close() end
            if svg_data == "" then
              send_and_close(http_response("500 Internal Server Error", "text/plain", "Empty SVG output"))
              return
            end
            send_and_close(http_response("200 OK", "image/svg+xml", svg_data))
          end)
          return
        end

        local resp
        if path == "/api/state" then
          resp = http_response("200 OK", "application/json", get_state_payload())
        elseif path == "/api/diff_base" then
          local ref_enc = (query or ""):match("ref=([^&]+)")
          local ref = url_decode(ref_enc)
          if ref ~= "" then
            local target_buf = (active_buf and vim.api.nvim_buf_is_valid(active_buf)) and active_buf or vim.api.nvim_get_current_buf()
            pcall(function()
              local spec_diff = require("super-markdown.spec.diff")
              spec_diff.invalidate_cache(target_buf)
              spec_diff.render(target_buf, { base_ref = ref })
            end)
            active_version = active_version + 1
          end
          resp = http_response("200 OK", "application/json", vim.fn.json_encode({ ok = true, base_ref = ref }))
        elseif path == "/api/layout" then
          local mode_enc = (query or ""):match("mode=([^&]+)")
          local mode = url_decode(mode_enc)
          if mode == "" and req_body ~= "" then
            local ok_j, parsed = pcall(vim.json.decode, req_body)
            if ok_j and type(parsed) == "table" and type(parsed.layout or parsed.mode) == "string" then
              mode = parsed.layout or parsed.mode
            else
              mode = vim.trim(req_body)
            end
          end
          local normalized = normalize_layout(mode)
          if normalized then
            local active_layout = M.set_layout(normalized, { silent = true })
            resp = http_response("200 OK", "application/json", vim.fn.json_encode({ ok = true, layout = active_layout }))
          else
            resp = http_response("400 Bad Request", "application/json", vim.fn.json_encode({ ok = false, error = "Invalid layout (use: centered, wide, full)" }))
          end
        elseif path == "/api/theme" then
          local name_enc = (query or ""):match("name=([^&]+)") or (query or ""):match("theme=([^&]+)")
          local name = url_decode(name_enc)
          if name == "" and req_body ~= "" then
            local ok_j, parsed = pcall(vim.json.decode, req_body)
            if ok_j and type(parsed) == "table" and type(parsed.theme or parsed.name) == "string" then
              name = parsed.theme or parsed.name
            else
              name = vim.trim(req_body)
            end
          end
          local normalized = normalize_theme(name)
          if normalized then
            local active_theme = M.set_theme(normalized, { silent = true })
            resp = http_response("200 OK", "application/json", vim.fn.json_encode({ ok = true, theme = active_theme }))
          else
            resp = http_response("400 Bad Request", "application/json", vim.fn.json_encode({ ok = false, error = "Invalid theme" }))
          end
        elseif path == "/api/close" then
          resp = http_response("200 OK", "application/json", '{"closed":true}')
          vim.schedule(function()
            M.stop()
          end)
        elseif path == "/" or path == "/index.html" then
          resp = http_response("200 OK", "text/html", M._build_html())
        else
          resp = http_response("404 Not Found", "text/plain", "Not Found")
        end
        send_and_close(resp)
      end)
    end)
  end)

  local url = string.format("http://127.0.0.1:%d/", server_port)
  open_preview(url)
  vim.notify(string.format("SuperMarkdown Live Web Preview started at %s (Mermaid.js + Git Diff)", url), vim.log.levels.INFO)
  return server_port, url
end

--- Launch a side-by-side browser preview (in-Neovim vsplit via Carbonyl by default, or external chromeless window)
function M.start_side_by_side(bufnr, opts)
  opts = vim.tbl_extend("force", opts or {}, { side_by_side = true, split = (opts and opts.split) or "vsplit", open_browser = true })
  return M.start(bufnr, opts)
end

--- Launch the live web preview explicitly inside a Neovim :terminal split (Carbonyl)
function M.start_nvim(bufnr, opts)
  opts = vim.tbl_extend("force", opts or {}, { in_nvim = true, open_browser = true })
  return M.start(bufnr, opts)
end

--- Launch the live web preview in browser-only mode (fills the entire Neovim window, hiding editor splits)
function M.start_only(bufnr, opts)
  opts = vim.tbl_extend("force", opts or {}, { in_nvim = true, split = "only", only = true, focus = true, open_browser = true })
  return M.start(bufnr, opts)
end

--- Launch the live web preview explicitly in an external OS browser window
function M.start_external(bufnr, opts)
  opts = vim.tbl_extend("force", opts or {}, { external = true, open_browser = true })
  return M.start(bufnr, opts)
end

--- Set or cycle web_preview.open_in ("nvim" | "external" | "builtin")
--- @param mode? string
--- @return string active_mode
function M.set_open_in(mode)
  config.options.web_preview = config.options.web_preview or {}
  local cur = config.options.web_preview.open_in or "external"
  local valid = { nvim = "nvim", external = "external", builtin = "builtin", pane = "builtin" }
  local next_mode
  if not mode or mode == "" or mode == "cycle" or mode == "toggle" then
    local order = { "nvim", "builtin", "external" }
    local idx = 1
    for i, m in ipairs(order) do
      if m == (valid[cur] or "external") then
        idx = i
        break
      end
    end
    next_mode = order[(idx % #order) + 1]
  elseif valid[mode] then
    next_mode = valid[mode]
  else
    vim.notify("SuperMarkdown: Invalid web preview mode '" .. tostring(mode) .. "' (use: nvim, builtin, external)", vim.log.levels.WARN)
    return cur
  end
  config.options.web_preview.open_in = next_mode
  vim.notify("SuperMarkdown: Web Preview Mode ➔ " .. next_mode, vim.log.levels.INFO)
  return next_mode
end

--- Stop the live web preview server (and close any in-Neovim browser split)
--- @param silent? boolean
function M.stop(silent)
  vim.api.nvim_clear_autocmds({ group = AUGROUP })
  M.close_terminal()
  if server then
    pcall(function() server:close() end)
    server = nil
  end
  server_port = nil
  if not silent then
    vim.notify("SuperMarkdown Live Web Preview stopped", vim.log.levels.INFO)
  end
end

function M.is_running()
  return server ~= nil and server_port ~= nil
end

function M.get_url()
  if not server_port then return nil end
  return string.format("http://127.0.0.1:%d/", server_port)
end

--- Toggle the live web preview server
function M.toggle(bufnr)
  if M.is_running() then
    M.stop()
  else
    M.start(bufnr, { open_browser = true })
  end
end

return M
