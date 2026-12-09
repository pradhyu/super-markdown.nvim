local config = require("super-markdown.config")
local ascii = require("super-markdown.mermaid.ascii")
local mmdc = require("super-markdown.mermaid.mmdc")

local M = {}

local function get_cache_dir()
  local dir = config.options.mermaid.cache_dir
  if vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, "p")
  end
  return dir
end

function M.compile(mermaid_code, callback)
  local hash = mmdc.cache_key(mermaid_code)
  local cache_dir = get_cache_dir()
  local png_path = string.format("%s/%s.png", cache_dir, hash)
  local svg_path = string.format("%s/%s.svg", cache_dir, hash)

  -- Check if cached PNG already exists (option-aware cache key)
  local cached_png = mmdc.get_cached_png(mermaid_code)
  if cached_png then
    callback(nil, {
      png = cached_png,
      svg = svg_path,
      hash = hash,
      ascii = ascii.render(mermaid_code),
      cached = true,
    })
    return
  end

  -- Prefer local mmdc CLI when available (proper PNG conversion with full config options)
  if mmdc.is_available() then
    mmdc.compile(mermaid_code, nil, function(err, res)
      if not err and res and res.png then
        callback(nil, {
          png = res.png,
          svg = svg_path,
          hash = res.hash or hash,
          width = res.width,
          height = res.height,
          ascii = ascii.render(mermaid_code),
          cached = res.cached or false,
        })
      else
        M.compile_via_api(mermaid_code, hash, svg_path, png_path, callback)
      end
    end)
    return
  end

  -- Fallback to cloud API
  M.compile_via_api(mermaid_code, hash, svg_path, png_path, callback)
end

function M.compile_via_api(mermaid_code, hash, svg_path, png_path, callback)
  -- Privacy-first: do not send diagram source to third-party cloud endpoints unless explicitly opted in
  if not (config.options and config.options.mermaid and config.options.mermaid.allow_cloud == true) then
    callback("Cloud Mermaid API disabled (set mermaid.allow_cloud = true to enable)", {
      png = nil,
      svg = nil,
      hash = hash,
      ascii = ascii.render(mermaid_code),
    })
    return
  end

  local theme = config.options.mermaid.theme or "dark"
  local payload = vim.fn.json_encode({
    code = mermaid_code,
    mermaid = { theme = theme },
  })
  local encoded = vim.base64.encode(payload)
  local url = config.options.mermaid.api_url .. encoded

  -- Fetch SVG asynchronously via curl
  vim.system({ "curl", "-s", "--connect-timeout", "5", "-o", svg_path, url }, {}, function(curl_obj)
    vim.schedule(function()
      if curl_obj.code ~= 0 or vim.fn.getfsize(svg_path) <= 0 then
        pcall(os.remove, svg_path)
        callback("Failed to download Mermaid SVG", {
          png = nil,
          svg = nil,
          hash = hash,
          ascii = ascii.render(mermaid_code),
        })
        return
      end

      -- Check if file contains valid SVG content
      local svg_file = io.open(svg_path, "r")
      local header = svg_file and svg_file:read(200) or ""
      if svg_file then svg_file:close() end

      if not (header:find("<svg") or header:find("<?xml")) then
        pcall(os.remove, svg_path)
        callback("Invalid SVG response from endpoint", {
          png = nil,
          svg = nil,
          hash = hash,
          ascii = ascii.render(mermaid_code),
        })
        return
      end

      -- Convert SVG to HiDPI PNG: prefer rsvg-convert (crispest SVG text), fallback to ImageMagick
      local conv_cmd = nil
      if vim.fn.executable("rsvg-convert") == 1 then
        conv_cmd = { "rsvg-convert", "-z", "2", "-f", "png", "-o", png_path, svg_path }
      elseif vim.fn.executable("magick") == 1 then
        conv_cmd = { "magick", "-density", "192", "-background", "none", svg_path, png_path }
      elseif vim.fn.executable("magick.exe") == 1 then
        conv_cmd = { "magick.exe", "-density", "192", "-background", "none", svg_path, png_path }
      end

      if conv_cmd then
        vim.system(conv_cmd, {}, function(conv_obj)
          vim.schedule(function()
            local success = (conv_obj.code == 0 and vim.fn.getfsize(png_path) > 0)
            if success then
              callback(nil, {
                png = png_path,
                svg = svg_path,
                hash = hash,
                ascii = ascii.render(mermaid_code),
              })
            else
              pcall(os.remove, png_path)
              callback("Image conversion failed", {
                png = nil,
                svg = svg_path,
                hash = hash,
                ascii = ascii.render(mermaid_code),
              })
            end
          end)
        end)
      else
        callback(nil, {
          png = nil,
          svg = svg_path,
          hash = hash,
          ascii = ascii.render(mermaid_code),
        })
      end
    end)
  end)
end

return M
