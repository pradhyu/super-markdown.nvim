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
local AUGROUP = vim.api.nvim_create_augroup("SuperMarkdownWebPreview", { clear = true })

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
local function get_state_payload()
  local bufnr = active_buf
  if not (bufnr and vim.api.nvim_buf_is_valid(bufnr)) then
    bufnr = vim.api.nvim_get_current_buf()
  end

  local lines = {}
  local filename = "Untitled.md"
  local tick = 0
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local name = vim.api.nvim_buf_get_name(bufnr)
    if name ~= "" then
      filename = vim.fs.basename(name)
    end
    tick = vim.api.nvim_buf_get_changedtick(bufnr)
  end

  -- Include git diff summary if available
  local diff_stats = { added = 0, modified = 0, deleted = 0 }
  local diff_hunks = {}
  local ok_diff, spec_diff = pcall(require, "super-markdown.spec.diff")
  if ok_diff and bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    local hunks, stats = spec_diff.compute_diff(bufnr)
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
  end

  local theme = vim.o.background == "light" and "light" or "dark"
  return vim.fn.json_encode({
    version = active_version,
    tick = tick,
    filename = filename,
    theme = theme,
    markdown = table.concat(lines, "\n"),
    diff_stats = diff_stats,
    diff_hunks = diff_hunks,
  })
end

--- Build the standalone HTML page with Mermaid.js + Marked + Spec Callouts + Diff Drawer
function M._build_html()
  return [[<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>SuperMarkdown Live Preview</title>
  <script src="https://cdn.jsdelivr.net/npm/marked/marked.min.js"></script>
  <script src="https://cdn.jsdelivr.net/npm/mermaid@11/dist/mermaid.min.js"></script>
  <style>
    :root {
      --bg: #1a1b26;
      --surface: #24283b;
      --border: #3b4261;
      --fg: #c0caf5;
      --muted: #787c99;
      --accent: #7aa2f7;
      --green: #9ece6a;
      --amber: #e0af68;
      --red: #f7768e;
      --purple: #bb9af7;
      --add-bg: rgba(158, 206, 106, 0.14);
      --mod-bg: rgba(224, 175, 104, 0.14);
      --del-bg: rgba(247, 118, 142, 0.14);
    }
    body.light {
      --bg: #ffffff;
      --surface: #f3f4f6;
      --border: #d1d5db;
      --fg: #1f2937;
      --muted: #6b7280;
      --accent: #2563eb;
      --green: #16a34a;
      --amber: #d97706;
      --red: #dc2626;
      --purple: #7c3aed;
      --add-bg: rgba(22, 163, 74, 0.10);
      --mod-bg: rgba(217, 119, 6, 0.10);
      --del-bg: rgba(220, 38, 38, 0.10);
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
    main { max-width: 960px; margin: 0 auto; padding: 28px 24px 80px; }
    h1, h2, h3, h4 { color: var(--accent); border-bottom: 1px solid var(--border); padding-bottom: 4px; margin-top: 1.6em; }
    h3, h4 { border-bottom: none; }
    a { color: var(--accent); }
    code { background: var(--surface); padding: 2px 6px; border-radius: 4px; font-size: 0.9em; }
    pre { background: var(--surface); padding: 14px; border-radius: 8px; overflow-x: auto; border: 1px solid var(--border); }
    pre code { background: transparent; padding: 0; }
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
      padding: 18px;
      margin: 18px 0;
      overflow: auto;
      text-align: center;
      cursor: zoom-in;
    }
    .mermaid-wrap:hover { border-color: var(--accent); }
    .mermaid-wrap svg { max-width: 100%; height: auto; }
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
      background: rgba(0, 0, 0, 0.85);
      align-items: center;
      justify-content: center;
      padding: 24px;
    }
    #modal.open { display: flex; }
    #modal-inner {
      background: var(--bg);
      border: 1px solid var(--border);
      border-radius: 12px;
      padding: 20px;
      max-width: 96vw;
      max-height: 92vh;
      overflow: auto;
      position: relative;
    }
    #modal-inner svg { min-width: 60vw; height: auto; }
    #modal-close { position: fixed; top: 18px; right: 24px; z-index: 60; font-size: 14px; padding: 6px 14px; }
  </style>
</head>
<body>
  <header>
    <div class="title"><span class="dot"></span><span id="filename">SuperMarkdown</span></div>
    <div class="controls">
      <span id="diff-badges"></span>
      <button id="btn-diff" onclick="toggleDiff()">Git Diff</button>
      <button id="btn-theme" onclick="toggleTheme()">Theme</button>
    </div>
  </header>
  <main>
    <section id="diff-panel"></section>
    <article id="content">Loading preview...</article>
  </main>
  <div id="modal" onclick="if (event.target === this) closeModal()">
    <button id="modal-close" onclick="closeModal()">Close (Esc)</button>
    <div id="modal-inner"></div>
  </div>
  <script>
    let lastKey = "";
    let userTheme = null;
    let diagramIdx = 0;

    function applyTheme(t) {
      document.body.classList.toggle("light", t === "light");
      if (window.mermaid) {
        mermaid.initialize({ startOnLoad: false, theme: t === "light" ? "default" : "dark", securityLevel: "loose" });
      }
    }
    function toggleTheme() {
      const next = document.body.classList.contains("light") ? "dark" : "light";
      userTheme = next;
      applyTheme(next);
      lastKey = "";
      poll();
    }
    function toggleDiff() {
      document.getElementById("diff-panel").classList.toggle("open");
    }
    function closeModal() {
      document.getElementById("modal").classList.remove("open");
    }
    document.addEventListener("keydown", (e) => { if (e.key === "Escape") closeModal(); });

    function escapeHtml(s) {
      return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
    }

    function renderDiffPanel(stats, hunks) {
      const badges = document.getElementById("diff-badges");
      const total = (stats.added || 0) + (stats.modified || 0) + (stats.deleted || 0);
      badges.innerHTML = total > 0
        ? `<span class="badge b-add">+${stats.added}</span> <span class="badge b-mod">~${stats.modified}</span> <span class="badge b-del">-${stats.deleted}</span>`
        : `<span style="color:var(--muted)">In sync with HEAD</span>`;

      const panel = document.getElementById("diff-panel");
      if (!hunks || hunks.length === 0) {
        panel.innerHTML = `<div style="color:var(--muted)">No uncommitted changes against HEAD.</div>`;
        return;
      }
      panel.innerHTML = `<div style="font-weight:600;margin-bottom:8px;">Changes vs HEAD</div>` + hunks.map((h, i) => {
        const dels = (h.old_lines || []).map(l => `<div class="diff-line diff-del">- ${escapeHtml(l)}</div>`).join("");
        const adds = (h.new_lines || []).map(l => `<div class="diff-line diff-add">+ ${escapeHtml(l)}</div>`).join("");
        return `<div class="diff-hunk"><div style="color:var(--muted);margin-bottom:4px;">Hunk #${i + 1} (${h.type}) at line ${h.start_line}</div>${dels}${adds}</div>`;
      }).join("");
    }

    async function renderMarkdown(md) {
      const el = document.getElementById("content");
      if (!window.marked) {
        el.innerHTML = `<pre>${escapeHtml(md)}</pre>`;
        return;
      }
      const renderer = new marked.Renderer();
      const origCode = renderer.code.bind(renderer);
      renderer.code = function(tokenOrCode, lang) {
        const text = typeof tokenOrCode === "object" ? tokenOrCode.text : tokenOrCode;
        const language = typeof tokenOrCode === "object" ? (tokenOrCode.lang || "") : (lang || "");
        if (language.trim().toLowerCase() === "mermaid") {
          const id = "mmd-" + (++diagramIdx);
          return `<div class="mermaid-wrap" data-mermaid-id="${id}"><div class="mermaid" id="${id}">${escapeHtml(text)}</div></div>`;
        }
        return origCode(tokenOrCode, lang);
      };
      el.innerHTML = marked.parse(md, { renderer, gfm: true, breaks: false });

      // Style GitHub / Spec review callouts
      el.querySelectorAll("blockquote").forEach(bq => {
        const m = bq.textContent.trim().match(/^\[!([A-Z]+)\]/i);
        if (m) bq.classList.add("callout-" + m[1].toLowerCase());
      });

      // Render Mermaid SVGs & enable click-to-zoom modal
      if (window.mermaid) {
        const nodes = el.querySelectorAll(".mermaid");
        for (const node of nodes) {
          try {
            const code = node.textContent;
            const { svg } = await mermaid.render("svg-" + (++diagramIdx), code);
            node.innerHTML = svg;
            node.parentElement.onclick = () => {
              document.getElementById("modal-inner").innerHTML = svg;
              document.getElementById("modal").classList.add("open");
            };
          } catch (err) {
            node.innerHTML = `<pre style="color:var(--red);text-align:left;">Mermaid render error: ${escapeHtml(err.message || err)}</pre>`;
          }
        }
      }
    }

    async function poll() {
      try {
        const res = await fetch("/api/state", { cache: "no-store" });
        if (!res.ok) return;
        const data = await res.json();
        const key = `${data.filename}:${data.version}:${data.tick}:${userTheme || data.theme}`;
        if (key !== lastKey) {
          lastKey = key;
          document.getElementById("filename").textContent = data.filename;
          document.title = data.filename + " — SuperMarkdown";
          applyTheme(userTheme || data.theme);
          renderDiffPanel(data.diff_stats || {}, data.diff_hunks || []);
          await renderMarkdown(data.markdown || "");
        }
      } catch (_) {}
    }

    poll();
    setInterval(poll, 700);
  </script>
</body>
</html>]]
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
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = AUGROUP,
    callback = function()
      M.stop(true)
    end,
  })

  if server and server_port then
    local url = string.format("http://127.0.0.1:%d/", server_port)
    if opts.open_browser ~= false then
      M.open_url(url)
    end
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
    client:read_start(function(rerr, chunk)
      if rerr or not chunk then
        pcall(function() client:close() end)
        return
      end
      req_buf = req_buf .. chunk
      if req_buf:find("\r\n\r\n", 1, true) then
        local path = req_buf:match("^%u+%s+([^%s%?]+)") or "/"
        vim.schedule(function()
          local resp
          if path == "/api/state" then
            resp = http_response("200 OK", "application/json", get_state_payload())
          elseif path == "/" or path == "/index.html" then
            resp = http_response("200 OK", "text/html", M._build_html())
          else
            resp = http_response("404 Not Found", "text/plain", "Not Found")
          end
          pcall(function()
            client:write(resp, function()
              pcall(function() client:shutdown() end)
              pcall(function() client:close() end)
            end)
          end)
        end)
      end
    end)
  end)

  local url = string.format("http://127.0.0.1:%d/", server_port)
  if opts.open_browser ~= false then
    M.open_url(url)
  end
  vim.notify(string.format("SuperMarkdown Live Web Preview started at %s (Mermaid.js + Git Diff)", url), vim.log.levels.INFO)
  return server_port, url
end

--- Stop the live web preview server
--- @param silent? boolean
function M.stop(silent)
  vim.api.nvim_clear_autocmds({ group = AUGROUP })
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
