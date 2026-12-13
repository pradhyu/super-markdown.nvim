local config = require("super-markdown.config")

local M = {}

--- Resolved path or command to run termaid
local _cached_cmd = nil
local _cached_available = nil
local _render_cache = {}
local _render_cache_order = {}
local _render_inflight = {}
local MAX_RENDER_CACHE = 128

local function cache_put(key, val)
  if not _render_cache[key] then
    table.insert(_render_cache_order, key)
    if #_render_cache_order > MAX_RENDER_CACHE then
      local oldest = table.remove(_render_cache_order, 1)
      if oldest then
        _render_cache[oldest] = nil
      end
    end
  end
  _render_cache[key] = val
end

--- Highlight mapping for termaid's styled-json tokens
local STYLE_MAP = {
  node = "SuperMarkdownTableBorder",
  edge = "SuperMarkdownMermaidArrow",
  arrow = "SuperMarkdownMermaidArrow",
  label = "SuperMarkdownMermaidNodeLabel",
  edge_label = "SuperMarkdownMermaidEdgeLabel",
  subgraph = "SuperMarkdownCodeBorder",
  subgraph_label = "SuperMarkdownH3",
  default = "None",
}

local SECTION_HLS = {
  "SuperMarkdownH1",
  "SuperMarkdownH2",
  "SuperMarkdownH3",
  "SuperMarkdownH4",
  "SuperMarkdownH5",
  "SuperMarkdownH6",
}

--- Find the best command to invoke termaid
function M.get_command()
  if _cached_cmd then
    return _cached_cmd
  end

  local t_opts = (config.options.mermaid and config.options.mermaid.termaid) or {}
  local custom_cmd = t_opts.cmd or "termaid"

  -- 1. Table command specified directly (e.g., { "python3", "-m", "termaid" } or { "/custom/bin/termaid" })
  if type(custom_cmd) == "table" and #custom_cmd > 0 then
    local expanded_tbl = {}
    for i, part in ipairs(custom_cmd) do
      if i == 1 then
        table.insert(expanded_tbl, vim.fn.expand(part))
      else
        table.insert(expanded_tbl, tostring(part))
      end
    end
    _cached_cmd = expanded_tbl
    return _cached_cmd
  end

  -- 2. String command specified
  if type(custom_cmd) == "string" then
    local expanded = vim.fn.expand(custom_cmd)
    if vim.fn.executable(expanded) == 1 then
      _cached_cmd = { expanded }
      return _cached_cmd
    end

    -- Check if string is a multi-token command line (e.g. "python3 -m termaid" or "uv run termaid")
    if custom_cmd:find("%s+") then
      local parts = vim.split(custom_cmd, "%s+", { trimempty = true })
      if #parts > 0 then
        local first = vim.fn.expand(parts[1])
        if vim.fn.executable(first) == 1 then
          parts[1] = first
          _cached_cmd = parts
          return _cached_cmd
        end
      end
    end
  end

  -- 3. Check ~/.local/bin/termaid
  local local_bin = vim.fn.expand("~/.local/bin/termaid")
  if vim.fn.executable(local_bin) == 1 then
    _cached_cmd = { local_bin }
    return _cached_cmd
  end

  -- 4. Check ~/.local/share/super-markdown/termaid-venv/bin/termaid
  local venv_bin = vim.fn.expand("~/.local/share/super-markdown/termaid-venv/bin/termaid")
  if vim.fn.executable(venv_bin) == 1 then
    _cached_cmd = { venv_bin }
    return _cached_cmd
  end

  -- 5. Check python3 -m termaid
  if vim.fn.executable("python3") == 1 then
    local test = vim.system({ "python3", "-m", "termaid", "--version" }):wait(1500)
    if test.code == 0 then
      _cached_cmd = { "python3", "-m", "termaid" }
      _cached_available = true
      return _cached_cmd
    end
  end

  -- Fallback to configured string (cached so we don't re-probe python3 on every render pass)
  local fallback = type(custom_cmd) == "string" and vim.fn.expand(custom_cmd) or "termaid"
  _cached_cmd = { fallback }
  return _cached_cmd
end

--- Clear cached command and rendered diagram cache (e.g. after install or config change)
function M.clear_cache()
  _cached_cmd = nil
  _cached_available = nil
  _render_cache = {}
  _render_cache_order = {}
  _render_inflight = {}
end

--- Check if termaid is installed and executable (avoids duplicate --version probe)
function M.is_available()
  if _cached_available ~= nil then
    return _cached_available
  end
  local cmd_tbl = M.get_command()
  if _cached_available ~= nil then
    return _cached_available
  end
  local first = cmd_tbl[1]
  if #cmd_tbl == 1 then
    _cached_available = (vim.fn.executable(first) == 1)
  else
    local res = vim.system({ unpack(cmd_tbl), "--version" }):wait(1500)
    _cached_available = (res.code == 0)
  end
  return _cached_available
end

--- Convert termaid styled-json chunk style string to Neovim highlight group
local function style_to_hl(style)
  if not style or style == "" then
    return "None"
  end
  if STYLE_MAP[style] then
    return STYLE_MAP[style]
  end
  local sec_idx = style:match("^section:(%d+)")
  if sec_idx then
    local n = (tonumber(sec_idx) or 0) % #SECTION_HLS + 1
    return SECTION_HLS[n]
  end
  if style:match("^sectionfg:") then
    return "SuperMarkdownMermaidNodeLabel"
  end
  if style:match("^class:") or style:match("^nodestyle:") then
    return "SuperMarkdownMermaidNodeLabel"
  elseif style:match("^linkstyle:") then
    return "SuperMarkdownMermaidArrow"
  elseif style:match("label") then
    return "SuperMarkdownMermaidNodeLabel"
  elseif style:match("edge") or style:match("arrow") then
    return "SuperMarkdownMermaidArrow"
  end
  return "SuperMarkdownTableBorder"
end

local function build_args_and_key(mermaid_code, opts)
  opts = opts or {}
  local t_opts = (config.options.mermaid and config.options.mermaid.termaid) or {}
  local cmd_tbl = M.get_command()

  local format = opts.format or t_opts.format or "styled-json"
  local args = {}
  for _, c in ipairs(cmd_tbl) do
    table.insert(args, c)
  end

  table.insert(args, "--format")
  table.insert(args, format)

  local arrow_style = opts.arrow_style or t_opts.arrow_style or "pointer"
  if arrow_style and arrow_style ~= "" then
    table.insert(args, "--arrow-style")
    table.insert(args, arrow_style)
  end

  local padding_x = opts.padding_x or t_opts.padding_x or 2
  table.insert(args, "--padding-x")
  table.insert(args, tostring(padding_x))

  local padding_y = opts.padding_y or t_opts.padding_y or 1
  table.insert(args, "--padding-y")
  table.insert(args, tostring(padding_y))

  local gap = opts.gap or t_opts.gap or 2
  table.insert(args, "--gap")
  table.insert(args, tostring(gap))

  local width = opts.width or t_opts.width or opts.max_width
  if width and tonumber(width) and tonumber(width) > 20 then
    table.insert(args, "--width")
    table.insert(args, tostring(width))
  end

  if opts.ascii or t_opts.ascii then
    table.insert(args, "--ascii")
  end

  local theme = opts.theme or t_opts.theme
  if theme and theme ~= "" and format == "text" then
    table.insert(args, "--theme")
    table.insert(args, theme)
  end

  local extra_args = opts.args or opts.extra_args or t_opts.args or t_opts.extra_args
  if type(extra_args) == "table" then
    for _, ea in ipairs(extra_args) do
      table.insert(args, tostring(ea))
    end
  end

  local cache_key = vim.fn.sha256(table.concat(args, "\0") .. "\0" .. (mermaid_code or ""))
  return args, format, cache_key
end

local function parse_termaid_output(res, format, cache_key)
  if not res or res.code ~= 0 or not res.stdout or res.stdout == "" then
    return false, {
      error = (res and res.stderr) or ("termaid returned non-zero status " .. tostring(res and res.code)),
    }
  end

  if format == "styled-json" then
    local ok_decode, data = pcall(vim.json.decode, res.stdout)
    if not ok_decode or not data or not data.lines then
      return false, { error = "Failed to parse termaid JSON output: " .. tostring(data) }
    end

    local virt_lines = {}
    local text_lines = {}

    for _, row in ipairs(data.lines) do
      local virt_row = {}
      local text_parts = {}
      for _, chunk in ipairs(row) do
        local txt = chunk.text or ""
        local hl = style_to_hl(chunk.style)
        table.insert(virt_row, { txt, hl })
        table.insert(text_parts, txt)
      end
      table.insert(virt_lines, virt_row)
      table.insert(text_lines, table.concat(text_parts))
    end

    local out = {
      virt_lines = virt_lines,
      text_lines = text_lines,
      is_styled = true,
      raw_json = data,
    }
    cache_put(cache_key, out)
    return true, out
  else
    -- Plain text output
    local text_lines = vim.split(res.stdout:gsub("\r\n", "\n"), "\n")
    while #text_lines > 0 and text_lines[#text_lines] == "" do
      table.remove(text_lines)
    end

    local ascii_mod = require("super-markdown.mermaid.ascii")
    local virt_lines = {}
    for _, line in ipairs(text_lines) do
      if ascii_mod.tokenize_line then
        table.insert(virt_lines, ascii_mod.tokenize_line(line))
      else
        table.insert(virt_lines, { { line, "SuperMarkdownTableBorder" } })
      end
    end

    local out = {
      virt_lines = virt_lines,
      text_lines = text_lines,
      is_styled = false,
    }
    cache_put(cache_key, out)
    return true, out
  end
end

--- Return cached termaid output if already rendered (O(1), never spawns subprocess)
function M.get_cached(mermaid_code, opts)
  local _, _, cache_key = build_args_and_key(mermaid_code, opts)
  return _render_cache[cache_key]
end

--- Render mermaid diagram code asynchronously via termaid with single-flight deduplication
--- @param mermaid_code string
--- @param opts table|nil
--- @param cb fun(ok: boolean, result: table)
function M.render_async(mermaid_code, opts, cb)
  local args, format, cache_key = build_args_and_key(mermaid_code, opts)
  local cached = _render_cache[cache_key]
  if cached then
    if cb then
      vim.schedule(function()
        pcall(cb, true, cached)
      end)
    end
    return
  end

  if _render_inflight[cache_key] then
    if cb then
      table.insert(_render_inflight[cache_key], cb)
    end
    return
  end
  _render_inflight[cache_key] = cb and { cb } or {}

  vim.system(args, { stdin = mermaid_code, timeout = 3500 }, function(res)
    vim.schedule(function()
      local ok, out = parse_termaid_output(res, format, cache_key)
      local waiters = _render_inflight[cache_key] or {}
      _render_inflight[cache_key] = nil
      for _, w in ipairs(waiters) do
        pcall(w, ok, out)
      end
    end)
  end)
end

--- Render mermaid diagram code using termaid
--- @param mermaid_code string
--- @param opts table|nil
--- @return boolean ok, table result: { text_lines = table, virt_lines = table, is_styled = boolean }
function M.render(mermaid_code, opts)
  local args, format, cache_key = build_args_and_key(mermaid_code, opts)
  local cached = _render_cache[cache_key]
  if cached then
    return true, cached
  end

  local res = vim.system(args, { stdin = mermaid_code }):wait(3500)
  return parse_termaid_output(res, format, cache_key)
end

return M
