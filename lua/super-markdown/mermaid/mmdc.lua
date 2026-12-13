local config = require("super-markdown.config")
local graphics = require("super-markdown.mermaid.graphics")

local M = {}

local _cached_cmd = nil
local _cached_available = nil
local _cached_rasterizer = nil -- { name = string, bin = string } | false
local _inflight = {} -- hash -> list of callbacks
local _inflight_svg = {} -- hash -> list of callbacks
local _inflight_raster = {} -- key -> list of callbacks
local _failed_hashes = {} -- hash -> concise error message

--- Clear cached command detection & failed compilation cache (e.g. after install or config change)
function M.clear_cache()
  _cached_cmd = nil
  _cached_available = nil
  _cached_rasterizer = nil
  _failed_hashes = {}
end

--- Return cached failure message if this exact diagram/options hash already failed to compile
--- @param mermaid_code string
--- @param opts table|nil
--- @return string|nil err
function M.get_error(mermaid_code, opts)
  local hash = M.cache_key(mermaid_code, opts)
  return _failed_hashes[hash]
end

--- Format raw mmdc/Puppeteer stderr into a concise, actionable single-line message
local function format_mmdc_error(stderr, code)
  stderr = vim.trim(stderr or "")
  if stderr == "" then
    return "mmdc exited with code " .. tostring(code)
  end
  -- Extract Mermaid parse/syntax error line if present
  local parse_err = stderr:match("(Parse error on line %d+:[^\r\n]*)")
    or stderr:match("(Syntax error in text[^\r\n]*)")
    or stderr:match("(Error:%s*[^\r\n]+)")
  if parse_err then
    return "mmdc: " .. vim.trim(parse_err)
  end
  local first_line = stderr:match("^([^\r\n]+)") or stderr
  return "mmdc failed: " .. vim.trim(first_line)
end

--- Ensure cache directory exists and return its path
local function get_cache_dir()
  local dir = (config.options.mermaid and config.options.mermaid.cache_dir)
    or (vim.fn.stdpath("cache") .. "/super_markdown/mermaid")
  if vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, "p")
  end
  return dir
end

--- Ensure a default Puppeteer config exists so Chromium runs reliably in containers/sandboxes/Wayland
local function get_default_puppeteer_config()
  local dir = get_cache_dir()
  local path = dir .. "/puppeteer-config.json"
  if vim.fn.filereadable(path) == 1 then
    return path
  end
  local f = io.open(path, "w")
  if f then
    f:write('{"args":["--no-sandbox","--disable-setuid-sandbox","--disable-crash-reporter","--disable-dev-shm-usage"]}\n')
    f:close()
    return path
  end
  return nil
end

--- Ensure a Mermaid JSON config with htmlLabels=false exists for native SVG rasterizers
--- (rsvg-convert, resvg, ImageMagick ignore HTML <foreignObject> elements, which causes missing text)
--- @param user_config_file string|nil
--- @return string|nil path
local function get_svg_mermaid_config(user_config_file)
  local dir = get_cache_dir()
  local cfg = {}
  local user_tag = "default"
  if type(user_config_file) == "string" and user_config_file ~= "" then
    local expanded = vim.fn.expand(user_config_file)
    local rf = io.open(expanded, "r")
    if rf then
      local raw = rf:read("*a")
      rf:close()
      local ok, decoded = pcall(vim.json.decode, raw or "")
      if ok and type(decoded) == "table" then
        cfg = decoded
        user_tag = vim.fn.sha256(raw or ""):sub(1, 10)
      end
    end
  end

  local path = dir .. "/svg-mermaid-config-" .. user_tag .. ".json"
  if vim.fn.filereadable(path) == 1 then
    return path
  end

  cfg.htmlLabels = false
  cfg.flowchart = type(cfg.flowchart) == "table" and cfg.flowchart or {}
  cfg.flowchart.htmlLabels = false
  cfg.class = type(cfg.class) == "table" and cfg.class or {}
  cfg.class.htmlLabels = false
  cfg.state = type(cfg.state) == "table" and cfg.state or {}
  cfg.state.htmlLabels = false

  local ok_enc, encoded = pcall(vim.json.encode, cfg)
  if not ok_enc then
    return nil
  end
  local wf = io.open(path, "w")
  if wf then
    wf:write(encoded .. "\n")
    wf:close()
    return path
  end
  return nil
end

--- Check whether an SVG file contains HTML <foreignObject> labels (unsupported by rsvg-convert/resvg/ImageMagick)
--- @param svg_path string
--- @return boolean
function M.svg_has_foreign_object(svg_path)
  if not svg_path or vim.fn.filereadable(svg_path) ~= 1 then
    return false
  end
  local f = io.open(svg_path, "r")
  if not f then
    return false
  end
  local content = f:read("*a") or ""
  f:close()
  return content:find("<foreignObject", 1, true) ~= nil
end

--- Resolve output directory for rendered PNGs (defaults to `<project_root>/.mmdc`)
--- @param bufnr number|nil
--- @return string dir, boolean is_project_dir
function M.resolve_output_dir(bufnr)
  local m_opts = (config.options.mermaid and config.options.mermaid.mmdc) or {}
  local out_dir = m_opts.output_dir
  if out_dir == nil then
    out_dir = ".mmdc"
  end
  if not out_dir or out_dir == "" then
    return get_cache_dir(), false
  end

  local base_dir = nil
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    local buf_name = vim.api.nvim_buf_get_name(bufnr)
    if buf_name and buf_name ~= "" then
      local root = vim.fs.root and vim.fs.root(buf_name, ".git") or nil
      base_dir = root or vim.fn.fnamemodify(buf_name, ":p:h")
    end
  end
  if not base_dir or base_dir == "" then
    base_dir = vim.fn.getcwd()
  end

  local dir
  if out_dir:sub(1, 1) == "/" or out_dir:match("^%a:[/\\]") then
    dir = out_dir
  else
    dir = base_dir:gsub("[/\\]+$", "") .. "/" .. out_dir
  end
  if vim.fn.isdirectory(dir) == 0 then
    pcall(vim.fn.mkdir, dir, "p")
  end
  if vim.fn.isdirectory(dir) == 1 then
    return dir, true
  end
  return get_cache_dir(), false
end

local _hashes_cache = {} -- path -> { mtime_key, data }

local function read_hashes(dir)
  local path = dir .. "/.hashes.json"
  local uv = vim.uv or vim.loop
  local st = uv and uv.fs_stat and uv.fs_stat(path)
  local mtime_key = st and string.format("%d:%d:%d", st.mtime and st.mtime.sec or 0, st.mtime and st.mtime.nsec or 0, st.size or 0) or nil
  if mtime_key then
    local cached = _hashes_cache[path]
    if cached and cached.mtime_key == mtime_key then
      return cached.data
    end
  end
  local f = io.open(path, "r")
  if not f then
    return {}
  end
  local raw = f:read("*a")
  f:close()
  local ok, data = pcall(vim.json.decode, raw or "")
  local tbl = (ok and type(data) == "table") and data or {}
  if mtime_key then
    _hashes_cache[path] = { mtime_key = mtime_key, data = tbl }
  end
  return tbl
end

local function write_hashes(dir, map)
  local path = dir .. "/.hashes.json"
  local ok, encoded = pcall(vim.json.encode, map)
  if not ok then
    return
  end
  local f = io.open(path, "w")
  if f then
    f:write(encoded)
    f:close()
    _hashes_cache[path] = nil
  end
end

--- Resolve target PNG path for a Mermaid diagram (human-readable name in `.mmdc/` when tied to a markdown file)
--- @param mermaid_code string
--- @param opts table|nil { bufnr?, diagram_index?, ... }
--- @return string png_path, string hash, string out_dir, string filename
function M.resolve_png_path(mermaid_code, opts)
  opts = opts or {}
  local hash = M.cache_key(mermaid_code, opts)
  local out_dir, is_project = M.resolve_output_dir(opts.bufnr)
  local filename
  if is_project and opts.bufnr and vim.api.nvim_buf_is_valid(opts.bufnr) then
    local buf_name = vim.api.nvim_buf_get_name(opts.bufnr)
    if buf_name and buf_name ~= "" then
      local stem = vim.fn.fnamemodify(buf_name, ":t:r"):gsub("[^%w%-%_]", "_")
      if opts.diagram_index then
        filename = string.format("%s_diagram_%d.png", stem, opts.diagram_index)
      else
        filename = string.format("%s_%s.png", stem, hash:sub(1, 8))
      end
    end
  end
  if not filename then
    filename = string.format("%s.png", hash:sub(1, 12))
  end
  return out_dir .. "/" .. filename, hash, out_dir, filename
end

--- Resolve the best command table to invoke mmdc (@mermaid-js/mermaid-cli)
--- @return string[] cmd
function M.get_command()
  if _cached_cmd then
    return _cached_cmd
  end

  local m_opts = (config.options.mermaid and config.options.mermaid.mmdc) or {}
  local custom_cmd = m_opts.cmd or "mmdc"

  -- 1. Table command specified directly (e.g. { "npx", "-y", "@mermaid-js/mermaid-cli" })
  if type(custom_cmd) == "table" and #custom_cmd > 0 then
    local expanded_tbl = {}
    for i, part in ipairs(custom_cmd) do
      if i == 1 then
        table.insert(expanded_tbl, vim.fn.expand(tostring(part)))
      else
        table.insert(expanded_tbl, tostring(part))
      end
    end
    _cached_cmd = expanded_tbl
    return _cached_cmd
  end

  -- 2. String command specified
  if type(custom_cmd) == "string" and custom_cmd ~= "" then
    local expanded = vim.fn.expand(custom_cmd)
    if vim.fn.executable(expanded) == 1 then
      _cached_cmd = { expanded }
      return _cached_cmd
    end

    -- Multi-token string command (e.g. "npx -y @mermaid-js/mermaid-cli")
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

  -- 3. Standard platform binary names in PATH
  for _, candidate in ipairs({ "mmdc", "mmdc.cmd", "mmdc.exe" }) do
    if vim.fn.executable(candidate) == 1 then
      _cached_cmd = { candidate }
      return _cached_cmd
    end
  end

  -- 4. Common local install locations (Linux, macOS, Windows npm global)
  local local_candidates = {
    vim.fn.expand("~/.local/bin/mmdc"),
    vim.fn.getcwd() .. "/node_modules/.bin/mmdc",
    vim.fn.getcwd() .. "/node_modules/.bin/mmdc.cmd",
  }
  if vim.env.APPDATA and vim.env.APPDATA ~= "" then
    table.insert(local_candidates, vim.env.APPDATA .. "\\npm\\mmdc.cmd")
    table.insert(local_candidates, vim.env.APPDATA .. "/npm/mmdc.cmd")
  end
  table.insert(local_candidates, vim.fn.expand("~/AppData/Roaming/npm/mmdc.cmd"))
  for _, path in ipairs(local_candidates) do
    if vim.fn.executable(path) == 1 then
      _cached_cmd = { path }
      return _cached_cmd
    end
  end

  -- Fallback to configured string (cached to avoid re-probing on every render)
  local fallback = (type(custom_cmd) == "string" and custom_cmd ~= "") and vim.fn.expand(custom_cmd) or "mmdc"
  _cached_cmd = { fallback }
  return _cached_cmd
end

--- Check if mmdc CLI is installed and executable
--- @return boolean
function M.is_available()
  if _cached_available ~= nil then
    return _cached_available
  end
  local cmd_tbl = M.get_command()
  local first = cmd_tbl[1]
  if not first or first == "" then
    _cached_available = false
    return false
  end
  if #cmd_tbl == 1 then
    _cached_available = (vim.fn.executable(first) == 1)
  else
    if vim.fn.executable(first) ~= 1 then
      _cached_available = false
      return false
    end
    local ok, res = pcall(function()
      local probe = vim.list_extend(vim.deepcopy(cmd_tbl), { "--version" })
      return vim.system(probe):wait(3000)
    end)
    _cached_available = ok and res and res.code == 0 or false
  end
  return _cached_available
end

--- Check whether mmdc inline PNG rendering can be activated in the current environment
--- Requires both a supported graphics terminal (WezTerm, Ghostty/libghostty, Kitty) and mmdc CLI.
--- @param env table|nil optional env table for testing
--- @return boolean ok, string|nil reason
function M.can_render(env)
  local gfx_ok, term_type = graphics.is_supported(env)
  if not gfx_ok then
    return false, "terminal_unsupported"
  end
  if not M.is_available() then
    return false, "mmdc_missing"
  end
  return true, term_type
end

--- Get current configured mmdc PNG theme ("dark" | "light" | "forest" | "neutral" | "default")
function M.get_theme()
  local mermaid_opts = config.options.mermaid or {}
  local m_opts = mermaid_opts.mmdc or {}
  local raw = m_opts.theme or mermaid_opts.theme or "dark"
  if raw == "auto" then
    return (vim.o.background == "light") and "light" or "dark"
  end
  return tostring(raw):lower()
end

--- Set or toggle mmdc PNG theme ("dark" | "light" | "auto" | "forest" | "neutral" | "default" | "toggle")
function M.set_theme(theme)
  config.options.mermaid = config.options.mermaid or {}
  config.options.mermaid.mmdc = config.options.mermaid.mmdc or {}
  if not theme or theme == "" or theme == "toggle" then
    local cur = M.get_theme()
    theme = (cur == "dark") and "light" or "dark"
  else
    theme = tostring(theme):lower()
  end
  local valid = { dark = true, light = true, auto = true, default = true, forest = true, neutral = true }
  if not valid[theme] then
    vim.notify("SuperMarkdown: Invalid mmdc theme '" .. theme .. "' (use: dark, light, auto, forest, neutral, default)", vim.log.levels.WARN)
    return false
  end
  config.options.mermaid.mmdc.theme = theme
  if graphics.clear_png_cache then
    graphics.clear_png_cache()
  end
  local active = M.get_theme()
  vim.notify(string.format("SuperMarkdown: Mermaid PNG theme ➔ %s 󰡷", active), vim.log.levels.INFO)
  local pp = package.loaded["super-markdown.preview_pane"]
  if pp and pp.is_open and pp.is_open() then
    pp.refresh(true)
  end
  local mmd = package.loaded["super-markdown.mermaid"]
  if mmd and mmd.render_status then
    pcall(mmd.render_status, vim.api.nvim_get_current_buf())
  end
  return true
end

function M.toggle_theme()
  return M.set_theme("toggle")
end

--- Resolve merged mmdc options (maps "light" -> CLI "-t default" + "#ffffff", "dark" -> "-t dark" + "#1e1e2e")
local function resolve_opts(opts)
  opts = opts or {}
  local mermaid_opts = config.options.mermaid or {}
  local m_opts = mermaid_opts.mmdc or {}
  local theme_pref = opts.theme or M.get_theme()
  if theme_pref == "auto" then
    theme_pref = (vim.o.background == "light") and "light" or "dark"
  end
  local cli_theme = (theme_pref == "light") and "default" or theme_pref
  local bg = opts.background or m_opts.background or "auto"
  if bg == "auto" or bg == "" then
    bg = (theme_pref == "light" or theme_pref == "default" or theme_pref == "neutral") and "#ffffff" or "#1e1e2e"
  end
  return {
    theme = cli_theme,
    theme_label = theme_pref,
    background = bg,
    scale = opts.scale or m_opts.scale or 3,
    width = opts.width or m_opts.width,
    height = opts.height or m_opts.height,
    config_file = opts.config_file or m_opts.config_file,
    puppeteer_config = opts.puppeteer_config or m_opts.puppeteer_config,
    args = opts.args or m_opts.args or {},
    svg_mode = opts.svg_mode == true,
  }
end

--- Compute deterministic cache key incorporating diagram code and render options
--- @param mermaid_code string
--- @param opts table|nil
--- @return string hash
function M.cache_key(mermaid_code, opts)
  local r = resolve_opts(opts)
  local extra = type(r.args) == "table" and table.concat(r.args, " ") or ""
  local raw = table.concat({
    r.svg_mode and "mmdc-svg-v2" or "mmdc-v1",
    tostring(r.theme),
    tostring(r.background),
    tostring(r.scale),
    tostring(r.width or ""),
    tostring(r.height or ""),
    tostring(r.config_file or ""),
    tostring(r.puppeteer_config or ""),
    extra,
    mermaid_code or "",
  }, "\0")
  return vim.fn.sha256(raw)
end

--- Return cached PNG path if already compiled and valid, else nil
--- @param mermaid_code string
--- @param opts table|nil
--- @return string|nil png_path, string hash
function M.get_cached_png(mermaid_code, opts)
  local png_path, hash, out_dir, filename = M.resolve_png_path(mermaid_code, opts)
  if vim.fn.filereadable(png_path) == 1 and vim.fn.getfsize(png_path) > 0 then
    local hashes = read_hashes(out_dir)
    -- For index-named files (e.g. README_diagram_1.png), verify content hash matches
    if filename:match("_diagram_%d+%.png$") then
      if hashes[filename] == hash then
        return png_path, hash
      end
      return nil, hash
    end
    return png_path, hash
  end
  return nil, hash
end

--- Build the full mmdc command argument list for PNG conversion
--- @param mmd_path string input .mmd file path
--- @param png_path string output .png file path
--- @param opts table|nil
--- @return string[] args
function M.build_args(mmd_path, png_path, opts)
  local r = resolve_opts(opts)
  local args = vim.deepcopy(M.get_command())

  table.insert(args, "-i")
  table.insert(args, mmd_path)
  table.insert(args, "-o")
  table.insert(args, png_path)

  if r.theme and r.theme ~= "" then
    table.insert(args, "-t")
    table.insert(args, tostring(r.theme))
  end

  if r.background and r.background ~= "" then
    table.insert(args, "-b")
    table.insert(args, tostring(r.background))
  end

  if r.scale and tonumber(r.scale) then
    table.insert(args, "-s")
    table.insert(args, tostring(r.scale))
  end

  if r.width and tonumber(r.width) then
    table.insert(args, "-w")
    table.insert(args, tostring(r.width))
  end

  if r.height and tonumber(r.height) then
    table.insert(args, "-H")
    table.insert(args, tostring(r.height))
  end

  local is_svg_out = r.svg_mode or (type(png_path) == "string" and png_path:match("%.svg$") ~= nil)
  if is_svg_out then
    local svg_cfg = get_svg_mermaid_config(r.config_file)
    if svg_cfg and vim.fn.filereadable(svg_cfg) == 1 then
      table.insert(args, "-c")
      table.insert(args, svg_cfg)
    end
  elseif type(r.config_file) == "string" and r.config_file ~= "" then
    local expanded = vim.fn.expand(r.config_file)
    if vim.fn.filereadable(expanded) == 1 then
      table.insert(args, "-c")
      table.insert(args, expanded)
    end
  end

  if type(r.puppeteer_config) == "string" and r.puppeteer_config ~= "" then
    local expanded = vim.fn.expand(r.puppeteer_config)
    if vim.fn.filereadable(expanded) == 1 then
      table.insert(args, "-p")
      table.insert(args, expanded)
    end
  else
    local default_pptr = get_default_puppeteer_config()
    if default_pptr then
      table.insert(args, "-p")
      table.insert(args, default_pptr)
    end
  end

  if type(r.args) == "table" then
    for _, ea in ipairs(r.args) do
      table.insert(args, tostring(ea))
    end
  end

  return args
end

--- Compile Mermaid diagram code to PNG asynchronously using mmdc
--- Deduplicates concurrent compilations of the same diagram/options hash.
--- @param mermaid_code string
--- @param opts table|nil
--- @param callback fun(err: string|nil, result: table|nil)
function M.compile(mermaid_code, opts, callback)
  if type(opts) == "function" then
    callback = opts
    opts = nil
  end
  callback = callback or function() end

  local cached_png, hash = M.get_cached_png(mermaid_code, opts)
  if cached_png then
    _failed_hashes[hash] = nil
    local w, h = graphics.read_png_dimensions(cached_png)
    callback(nil, {
      png = cached_png,
      hash = hash,
      cached = true,
      width = w,
      height = h,
    })
    return
  end

  if not (opts and opts.force) and _failed_hashes[hash] then
    callback(_failed_hashes[hash], nil)
    return
  end

  if not M.is_available() then
    callback("mmdc CLI is not installed or not found in PATH", nil)
    return
  end

  -- Deduplicate concurrent compilations for the same hash
  if _inflight[hash] then
    table.insert(_inflight[hash], callback)
    return
  end
  _inflight[hash] = { callback }

  local function finish(err, res)
    local cbs = _inflight[hash] or {}
    _inflight[hash] = nil
    for _, cb in ipairs(cbs) do
      pcall(cb, err, res)
    end
  end

  local png_path, _, out_dir, filename = M.resolve_png_path(mermaid_code, opts)
  local mmd_path = string.format("%s/.%s.tmp.%d.mmd", out_dir, hash:sub(1, 12), vim.fn.getpid())
  local tmp_png = string.format("%s/.%s.tmp.%d.png", out_dir, hash:sub(1, 12), vim.fn.getpid())

  local f = io.open(mmd_path, "w")
  if not f then
    finish("Failed to write temporary Mermaid file: " .. mmd_path, nil)
    return
  end
  f:write(mermaid_code or "")
  f:close()

  local args = M.build_args(mmd_path, tmp_png, opts)

  local ok_sys, err_sys = pcall(vim.system, args, {}, function(obj)
    vim.schedule(function()
      pcall(os.remove, mmd_path)
      if obj.code == 0 and vim.fn.filereadable(tmp_png) == 1 and vim.fn.getfsize(tmp_png) > 0 then
        pcall(os.remove, png_path)
        local renamed = os.rename(tmp_png, png_path)
        if not renamed then
          pcall(vim.fn.rename, tmp_png, png_path)
        end
        _failed_hashes[hash] = nil
        local hashes = read_hashes(out_dir)
        hashes[filename] = hash
        write_hashes(out_dir, hashes)
        local w, h = graphics.read_png_dimensions(png_path)
        finish(nil, {
          png = png_path,
          hash = hash,
          cached = false,
          width = w,
          height = h,
        })
      else
        pcall(os.remove, tmp_png)
        local msg = format_mmdc_error(obj.stderr, obj.code)
        _failed_hashes[hash] = msg
        finish(msg, nil)
      end
    end)
  end)

  if not ok_sys then
    pcall(os.remove, mmd_path)
    pcall(os.remove, tmp_png)
    finish("Failed to spawn mmdc: " .. tostring(err_sys), nil)
  end
end

--- Detect the fastest installed native SVG-to-PNG rasterizer for runtime vector-sharp zoom
--- Prefers: resvg > rsvg-convert > magick > convert
--- @return string|nil name, string|nil bin
function M.detect_rasterizer()
  if _cached_rasterizer ~= nil then
    if _cached_rasterizer == false then
      return nil, nil
    end
    return _cached_rasterizer.name, _cached_rasterizer.bin
  end
  local candidates = {
    { name = "resvg", bins = { "resvg", "resvg.exe" } },
    { name = "rsvg-convert", bins = { "rsvg-convert", "rsvg-convert.exe" } },
    { name = "magick", bins = { "magick", "magick.exe" } },
    { name = "convert", bins = { "convert" } },
  }
  for _, c in ipairs(candidates) do
    for _, bin in ipairs(c.bins) do
      if vim.fn.executable(bin) == 1 then
        _cached_rasterizer = { name = c.name, bin = bin }
        return c.name, bin
      end
    end
  end
  _cached_rasterizer = false
  return nil, nil
end

--- Resolve target SVG path for a Mermaid diagram (stored alongside PNGs in `.mmdc/` or cache dir)
--- @param mermaid_code string
--- @param opts table|nil { bufnr?, diagram_index?, ... }
--- @return string svg_path, string hash, string out_dir, string filename
function M.resolve_svg_path(mermaid_code, opts)
  local s_opts = vim.tbl_extend("force", opts or {}, { svg_mode = true })
  local hash = M.cache_key(mermaid_code, s_opts)
  local out_dir, is_project = M.resolve_output_dir(s_opts.bufnr)
  local filename
  if is_project and s_opts.bufnr and vim.api.nvim_buf_is_valid(s_opts.bufnr) then
    local buf_name = vim.api.nvim_buf_get_name(s_opts.bufnr)
    if buf_name and buf_name ~= "" then
      local stem = vim.fn.fnamemodify(buf_name, ":t:r"):gsub("[^%w%-%_]", "_")
      if s_opts.diagram_index then
        filename = string.format("%s_diagram_%d.svg", stem, s_opts.diagram_index)
      else
        filename = string.format("%s_%s.svg", stem, hash:sub(1, 8))
      end
    end
  end
  if not filename then
    filename = string.format("%s.svg", hash:sub(1, 12))
  end
  return out_dir .. "/" .. filename, hash, out_dir, filename
end

--- Return cached SVG path if already compiled and valid, else nil
--- @param mermaid_code string
--- @param opts table|nil
--- @return string|nil svg_path, string hash
function M.get_cached_svg(mermaid_code, opts)
  local s_opts = vim.tbl_extend("force", opts or {}, { svg_mode = true })
  local svg_path, hash, out_dir, filename = M.resolve_svg_path(mermaid_code, s_opts)
  if vim.fn.filereadable(svg_path) == 1 and vim.fn.getfsize(svg_path) > 0 then
    if M.svg_has_foreign_object(svg_path) then
      return nil, hash
    end
    local hashes = read_hashes(out_dir)
    if filename:match("_diagram_%d+%.svg$") then
      if hashes[filename] == hash then
        return svg_path, hash
      end
      return nil, hash
    end
    return svg_path, hash
  end
  return nil, hash
end

--- Compile Mermaid diagram code to vector SVG asynchronously using mmdc
--- @param mermaid_code string
--- @param opts table|nil
--- @param callback fun(err: string|nil, result: table|nil)
function M.compile_svg(mermaid_code, opts, callback)
  if type(opts) == "function" then
    callback = opts
    opts = nil
  end
  local s_opts = vim.tbl_extend("force", opts or {}, { svg_mode = true })
  callback = callback or function() end

  local cached_svg, hash = M.get_cached_svg(mermaid_code, s_opts)
  if cached_svg then
    _failed_hashes[hash] = nil
    callback(nil, {
      svg = cached_svg,
      hash = hash,
      cached = true,
    })
    return
  end

  if not (s_opts and s_opts.force) and _failed_hashes[hash] then
    callback(_failed_hashes[hash], nil)
    return
  end

  if not M.is_available() then
    callback("mmdc CLI is not installed or not found in PATH", nil)
    return
  end

  if _inflight_svg[hash] then
    table.insert(_inflight_svg[hash], callback)
    return
  end
  _inflight_svg[hash] = { callback }

  local function finish(err, res)
    local cbs = _inflight_svg[hash] or {}
    _inflight_svg[hash] = nil
    for _, cb in ipairs(cbs) do
      pcall(cb, err, res)
    end
  end

  local svg_path, _, out_dir, filename = M.resolve_svg_path(mermaid_code, s_opts)
  local mmd_path = string.format("%s/.%s.svgtmp.%d.mmd", out_dir, hash:sub(1, 12), vim.fn.getpid())
  local tmp_svg = string.format("%s/.%s.svgtmp.%d.svg", out_dir, hash:sub(1, 12), vim.fn.getpid())

  local f = io.open(mmd_path, "w")
  if not f then
    finish("Failed to write temporary Mermaid file: " .. mmd_path, nil)
    return
  end
  f:write(mermaid_code or "")
  f:close()

  local args = M.build_args(mmd_path, tmp_svg, s_opts)

  local ok_sys, err_sys = pcall(vim.system, args, {}, function(obj)
    vim.schedule(function()
      pcall(os.remove, mmd_path)
      if obj.code == 0 and vim.fn.filereadable(tmp_svg) == 1 and vim.fn.getfsize(tmp_svg) > 0 then
        pcall(os.remove, svg_path)
        local renamed = os.rename(tmp_svg, svg_path)
        if not renamed then
          pcall(vim.fn.rename, tmp_svg, svg_path)
        end
        _failed_hashes[hash] = nil
        local hashes = read_hashes(out_dir)
        hashes[filename] = hash
        write_hashes(out_dir, hashes)
        finish(nil, {
          svg = svg_path,
          hash = hash,
          cached = false,
        })
      else
        pcall(os.remove, tmp_svg)
        local msg = format_mmdc_error(obj.stderr, obj.code)
        _failed_hashes[hash] = msg
        finish(msg, nil)
      end
    end)
  end)

  if not ok_sys then
    pcall(os.remove, mmd_path)
    pcall(os.remove, tmp_svg)
    finish("Failed to spawn mmdc: " .. tostring(err_sys), nil)
  end
end

--- Rasterize a vector SVG file to a crisp high-DPI PNG at the requested zoom level
--- @param svg_path string
--- @param opts table|nil { zoom?: number, base_width?: number, background?: string, hash?: string }
--- @param callback fun(err: string|nil, result: table|nil)
function M.rasterize_svg(svg_path, opts, callback)
  if type(opts) == "function" then
    callback = opts
    opts = nil
  end
  opts = opts or {}
  callback = callback or function() end

  if not svg_path or vim.fn.filereadable(svg_path) ~= 1 then
    callback("SVG file not found: " .. tostring(svg_path), nil)
    return
  end

  if M.svg_has_foreign_object(svg_path) then
    callback("SVG contains HTML <foreignObject> labels unsupported by native rasterizers", nil)
    return
  end

  local r_name, r_bin = M.detect_rasterizer()
  if not r_name or not r_bin then
    callback("No SVG rasterizer found (install resvg, librsvg/rsvg-convert, or ImageMagick)", nil)
    return
  end

  local zoom = math.max(0.5, math.min(6.0, tonumber(opts.zoom) or 1.0))
  local base_width = math.max(800, math.floor(tonumber(opts.base_width) or 1600))
  local target_w = math.min(8192, math.max(800, math.floor(base_width * zoom + 0.5)))

  local r = resolve_opts(opts)
  local bg = opts.background or r.background or "#1e1e2e"
  local stat = vim.uv.fs_stat(svg_path)
  local mtime_tag = stat and string.format("%d_%d", stat.mtime and stat.mtime.sec or 0, stat.size or 0) or "0"
  local key_seed = table.concat({ svg_path, mtime_tag, tostring(target_w), tostring(bg), r_name }, "\0")
  local r_hash = vim.fn.sha256(key_seed):sub(1, 16)

  local raster_dir = get_cache_dir() .. "/raster"
  if vim.fn.isdirectory(raster_dir) == 0 then
    vim.fn.mkdir(raster_dir, "p")
  end
  local out_png = string.format("%s/%s_w%d.png", raster_dir, r_hash, target_w)

  if vim.fn.filereadable(out_png) == 1 and vim.fn.getfsize(out_png) > 0 then
    local w, h = graphics.read_png_dimensions(out_png)
    callback(nil, {
      png = out_png,
      svg = svg_path,
      zoom = zoom,
      target_width = target_w,
      rasterizer = r_name,
      cached = true,
      width = w,
      height = h,
    })
    return
  end

  if _inflight_raster[out_png] then
    table.insert(_inflight_raster[out_png], callback)
    return
  end
  _inflight_raster[out_png] = { callback }

  local function finish(err, res)
    local cbs = _inflight_raster[out_png] or {}
    _inflight_raster[out_png] = nil
    for _, cb in ipairs(cbs) do
      pcall(cb, err, res)
    end
  end

  local tmp_png = string.format("%s/.%s.tmp.%d.png", raster_dir, r_hash, vim.fn.getpid())
  local cmd
  if r_name == "resvg" then
    cmd = { r_bin, "--width", tostring(target_w) }
    if bg and bg ~= "" and bg ~= "transparent" then
      table.insert(cmd, "--background")
      table.insert(cmd, bg)
    end
    table.insert(cmd, svg_path)
    table.insert(cmd, tmp_png)
  elseif r_name == "rsvg-convert" then
    cmd = { r_bin, "-w", tostring(target_w), "-f", "png", "-o", tmp_png }
    if bg and bg ~= "" and bg ~= "transparent" then
      table.insert(cmd, "-b")
      table.insert(cmd, bg)
    end
    table.insert(cmd, svg_path)
  else
    -- ImageMagick (magick / convert)
    local density = math.min(600, math.max(144, math.floor(144 * zoom + 0.5)))
    cmd = { r_bin, "-background", (bg and bg ~= "" and bg) or "none", "-density", tostring(density), svg_path, "-resize", tostring(target_w) .. "x", tmp_png }
  end

  local ok_sys, err_sys = pcall(vim.system, cmd, {}, function(obj)
    vim.schedule(function()
      if obj.code == 0 and vim.fn.filereadable(tmp_png) == 1 and vim.fn.getfsize(tmp_png) > 0 then
        pcall(os.remove, out_png)
        local renamed = os.rename(tmp_png, out_png)
        if not renamed then
          pcall(vim.fn.rename, tmp_png, out_png)
        end
        local w, h = graphics.read_png_dimensions(out_png)
        finish(nil, {
          png = out_png,
          svg = svg_path,
          zoom = zoom,
          target_width = target_w,
          rasterizer = r_name,
          cached = false,
          width = w,
          height = h,
        })
      else
        pcall(os.remove, tmp_png)
        local msg = vim.trim((obj.stderr or "") ~= "" and obj.stderr or ("SVG rasterizer exited with code " .. tostring(obj.code)))
        finish(msg, nil)
      end
    end)
  end)

  if not ok_sys then
    pcall(os.remove, tmp_png)
    finish("Failed to spawn SVG rasterizer: " .. tostring(err_sys), nil)
  end
end

--- Copy a rendered/rasterized high-res PNG into the project `.mmdc/` output folder
--- When zoom ~= 1.0, appends `_<pct>pct` (e.g. `showcase_diagram_1_250pct.png`);
--- when zoom == 1.0, saves directly to the canonical `<stem>_diagram_<idx>.png` and updates `.hashes.json`.
--- @param src_png string path to source PNG file
--- @param mermaid_code string
--- @param opts table|nil { bufnr?, diagram_index?, zoom? }
--- @return string|nil dest_path, string|nil err, number|nil width, number|nil height
function M.save_high_res_png(src_png, mermaid_code, opts)
  opts = opts or {}
  if not src_png or vim.fn.filereadable(src_png) ~= 1 then
    return nil, "Source PNG file not found"
  end

  local base_png, hash, out_dir, filename = M.resolve_png_path(mermaid_code, opts)
  local zoom = tonumber(opts.zoom) or 1.0
  local pct = math.floor(zoom * 100 + 0.5)
  local dest_path = base_png
  local is_canonical = true
  if pct ~= 100 then
    dest_path = base_png:gsub("%.png$", string.format("_%dpct.png", pct))
    is_canonical = false
  end

  if src_png ~= dest_path then
    local rf = io.open(src_png, "rb")
    if not rf then
      return nil, "Failed to read source PNG: " .. src_png
    end
    local bytes = rf:read("*a")
    rf:close()
    if not bytes or #bytes == 0 then
      return nil, "Source PNG is empty"
    end
    local wf = io.open(dest_path, "wb")
    if not wf then
      return nil, "Failed to write PNG to: " .. dest_path
    end
    wf:write(bytes)
    wf:close()
  end

  if is_canonical then
    local hashes = read_hashes(out_dir)
    hashes[filename] = hash
    write_hashes(out_dir, hashes)
  end

  local w, h = graphics.read_png_dimensions(dest_path)
  return dest_path, nil, w, h
end

--- Export all Mermaid diagrams in a markdown buffer as PNG files into `<project>/.mmdc/`
--- @param bufnr number|nil
--- @param callback fun(results: table)|nil
function M.export_buffer(bufnr, callback)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  if not M.is_available() then
    vim.notify("SuperMarkdown: 'mmdc' CLI is not installed or not found in PATH.", vim.log.levels.WARN)
    return
  end
  local mermaid_init = require("super-markdown.mermaid")
  local blocks = mermaid_init.get_blocks(bufnr)
  if #blocks == 0 then
    vim.notify("SuperMarkdown: No Mermaid diagrams found in buffer.", vim.log.levels.WARN)
    return
  end

  local out_dir = M.resolve_output_dir(bufnr)
  local total = #blocks
  local done = 0
  local rendered = 0
  local cached_n = 0
  local failed = 0
  local results = {}

  vim.notify(string.format("SuperMarkdown: Exporting %d Mermaid diagram(s) to %s ...", total, out_dir), vim.log.levels.INFO)

  for idx, block in ipairs(blocks) do
    M.compile(block.code, { bufnr = bufnr, diagram_index = idx }, function(err, res)
      done = done + 1
      if not err and res and res.png then
        if res.cached then
          cached_n = cached_n + 1
        else
          rendered = rendered + 1
        end
        results[idx] = res.png
      else
        failed = failed + 1
      end
      if done == total then
        local msg = string.format(
          "SuperMarkdown: Exported %d/%d Mermaid PNGs to %s (%d rendered, %d cached%s)",
          rendered + cached_n,
          total,
          out_dir,
          rendered,
          cached_n,
          failed > 0 and (", " .. failed .. " failed") or ""
        )
        vim.notify(msg, failed > 0 and vim.log.levels.WARN or vim.log.levels.INFO)
        if callback then
          pcall(callback, results)
        end
      end
    end)
  end
end

return M
