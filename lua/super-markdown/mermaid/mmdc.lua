local config = require("super-markdown.config")
local graphics = require("super-markdown.mermaid.graphics")

local M = {}

local _cached_cmd = nil
local _cached_available = nil
local _inflight = {} -- hash -> list of callbacks

--- Clear cached command detection (e.g. after install or config change)
function M.clear_cache()
  _cached_cmd = nil
  _cached_available = nil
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

  -- 4. Common local install locations
  local local_candidates = {
    vim.fn.expand("~/.local/bin/mmdc"),
    vim.fn.getcwd() .. "/node_modules/.bin/mmdc",
  }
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

--- Resolve merged mmdc options
local function resolve_opts(opts)
  opts = opts or {}
  local mermaid_opts = config.options.mermaid or {}
  local m_opts = mermaid_opts.mmdc or {}
  return {
    theme = opts.theme or m_opts.theme or mermaid_opts.theme or "dark",
    background = opts.background or m_opts.background or "transparent",
    scale = opts.scale or m_opts.scale or 2,
    width = opts.width or m_opts.width,
    height = opts.height or m_opts.height,
    config_file = opts.config_file or m_opts.config_file,
    puppeteer_config = opts.puppeteer_config or m_opts.puppeteer_config,
    args = opts.args or m_opts.args or {},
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
    "mmdc-v1",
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
  local hash = M.cache_key(mermaid_code, opts)
  local cache_dir = get_cache_dir()
  local png_path = string.format("%s/%s.png", cache_dir, hash)
  if vim.fn.filereadable(png_path) == 1 and vim.fn.getfsize(png_path) > 0 then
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

  if type(r.config_file) == "string" and r.config_file ~= "" then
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

  local cache_dir = get_cache_dir()
  local mmd_path = string.format("%s/%s.mmd", cache_dir, hash)
  local png_path = string.format("%s/%s.png", cache_dir, hash)
  local tmp_png = string.format("%s/%s.tmp.%d.png", cache_dir, hash, vim.fn.getpid())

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
      if obj.code == 0 and vim.fn.filereadable(tmp_png) == 1 and vim.fn.getfsize(tmp_png) > 0 then
        pcall(os.remove, png_path)
        local renamed = os.rename(tmp_png, png_path)
        if not renamed then
          pcall(vim.fn.rename, tmp_png, png_path)
        end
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
        local stderr = vim.trim(obj.stderr or "")
        local msg = stderr ~= "" and ("mmdc failed: " .. stderr) or ("mmdc exited with code " .. tostring(obj.code))
        finish(msg, nil)
      end
    end)
  end)

  if not ok_sys then
    pcall(os.remove, tmp_png)
    finish("Failed to spawn mmdc: " .. tostring(err_sys), nil)
  end
end

return M
