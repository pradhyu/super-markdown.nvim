local analyzer = require("super-markdown.spec.analyzer")
local config = require("super-markdown.config")
local link_tool = require("super-markdown.tools.link")

local M = {}

local SERVER_NAME = "super-markdown"
local attached_bufs = {} -- bufnr -> client_id

--- Convert heading title to GitHub-style anchor slug
--- @param title string
--- @return string
local function slugify(title)
  local s = vim.trim(title or ""):lower()
  s = s:gsub("[^%w%s%-_]", "")
  s = s:gsub("%s+", "-")
  return s
end

--- Guess markdown code fence language from filename
--- @param path string
--- @return string
local function lang_for_path(path)
  local ft = vim.filetype.match({ filename = path })
  if ft and ft ~= "" then
    return ft
  end
  local ext = (path:match("%.([%w_]+)$") or ""):lower()
  local map = {
    lua = "lua",
    py = "python",
    js = "javascript",
    ts = "typescript",
    tsx = "tsx",
    jsx = "jsx",
    rs = "rust",
    go = "go",
    sh = "bash",
    bash = "bash",
    zsh = "zsh",
    json = "json",
    yaml = "yaml",
    yml = "yaml",
    toml = "toml",
    sql = "sql",
    md = "markdown",
    vim = "vim",
    c = "c",
    cpp = "cpp",
    h = "c",
  }
  return map[ext] or ""
end

--- Find a token matching pattern under 1-indexed byte column `col`
--- @param line string
--- @param col number
--- @param pattern string
--- @return string|nil token, number|nil s_col, number|nil e_col
local function find_token_at(line, col, pattern)
  local pos = 1
  while true do
    local s, e, cap = line:find(pattern, pos)
    if not s then break end
    if col >= s and col <= e then
      return cap or line:sub(s, e), s, e
    end
    pos = e + 1
  end
  return nil, nil, nil
end

--- Find `@impl:` / `@test:` reference specifically under 1-indexed byte column `col`
--- (handles multiple `@impl:` / `@test:` tags on a single line)
--- @param line string
--- @param col number
--- @param bufnr number
--- @return table|nil
local function find_trace_tag_at(line, col, bufnr)
  local pos = 1
  while true do
    local s, e, role, target = line:find("@(impl)%s*:%s*([^%s,`%)%]]+)", pos)
    if not s then
      s, e, role, target = line:find("@(test)%s*:%s*([^%s,`%)%]]+)", pos)
    else
      -- Check if a @test tag appears earlier before this @impl
      local ts, te, trole, ttarget = line:find("@(test)%s*:%s*([^%s,`%)%]]+)", pos)
      if ts and ts < s then
        s, e, role, target = ts, te, trole, ttarget
      end
    end
    if not s then break end
    if col >= s and col <= e then
      local resolved, s_line, e_line = analyzer.resolve_reference(target, bufnr)
      return {
        kind = "file",
        role = role,
        raw = target,
        path = resolved or target,
        start_line = s_line,
        end_line = e_line,
        s_col = s,
        e_col = e,
      }
    end
    pos = e + 1
  end
  return nil
end

--- Build requirement definition index for a buffer
--- @param bufnr number
--- @param lines string[]
--- @return table<string, table>
local function index_requirements(bufnr, lines)
  local defs = {}
  local cur_req = nil

  for lnum, line in ipairs(lines) do
    local req_id, title = line:match("%*%*([%u][%u%d]+[%-%_]%d+)%*%*%s*:%s*(.*)$")
    if not req_id then
      req_id, title = line:match("^#+%s+([%u][%u%d]+[%-%_]%d+)%s*[:%-]?%s*(.*)$")
    end
    if not req_id then
      req_id, title = line:match("^%s*[-*]%s+%*?%*?([%u][%u%d]+[%-%_]%d+)%*?%*?%s*:%s*(.*)$")
    end
    if not req_id then
      -- Table row definition: | **REQ-01** | Description | ...
      local c1, c2 = line:match("^%s*|%s*`?%*?%*?([%u][%u%d]+[%-%_]%d+)%*?%*?`?%s*|%s*([^|]+)")
      if c1 and c2 and not c2:match("^%s*[-:]+%s*$") then
        req_id, title = c1, c2
      end
    end

    if req_id then
      cur_req = {
        id = req_id,
        title = vim.trim((title or ""):gsub("%s*|.*$", "")),
        lnum = lnum,
        desc = {},
        impl_refs = {},
        test_refs = {},
      }
      if not defs[req_id] then
        defs[req_id] = cur_req
      end
    elseif cur_req then
      if line:match("^#+%s+") or line:match("^%s*---+%s*$") then
        cur_req = nil
      else
        local found_tag = false
        for role, target in line:gmatch("@(impl)%s*:%s*([^%s,`%)%]]+)") do
          found_tag = true
          local resolved, s_l = analyzer.resolve_reference(target, bufnr)
          table.insert(cur_req.impl_refs, {
            role = role,
            target = target,
            resolved = resolved,
            exists = resolved ~= nil and analyzer.is_file_readable(resolved),
            line = s_l or 1,
          })
        end
        for role, target in line:gmatch("@(test)%s*:%s*([^%s,`%)%]]+)") do
          found_tag = true
          local resolved, s_l = analyzer.resolve_reference(target, bufnr)
          table.insert(cur_req.test_refs, {
            role = role,
            target = target,
            resolved = resolved,
            exists = resolved ~= nil and analyzer.is_file_readable(resolved),
            line = s_l or 1,
          })
        end
        if not found_tag and vim.trim(line) ~= "" and #cur_req.desc < 4 then
          if not line:match("^%s*|") then
            table.insert(cur_req.desc, vim.trim(line))
          end
        end
      end
    end
  end

  return defs
end

--- Count occurrences of a literal token across buffer lines
--- @param lines string[]
--- @param token string
--- @return number[] lnums
local function find_all_occurrences(lines, token)
  local escaped = token:gsub("([^%w])", "%%%1")
  local pat = "%f[%w_%-]" .. escaped .. "%f[^%w_%-]"
  local out = {}
  for i, line in ipairs(lines) do
    if line:find(pat) then
      table.insert(out, i)
    end
  end
  return out
end

--- Build markdown hover content for a local file reference
--- @param ref table
--- @return string markdown, table|nil def_loc
local function hover_for_file(ref)
  local role_badge = ref.role and ("`@" .. ref.role .. "` ") or ""
  local display_path = vim.fn.fnamemodify(ref.path, ":.")
  if not analyzer.is_file_readable(ref.path) then
    local md = table.concat({
      string.format("### %s`%s`", role_badge, ref.raw or display_path),
      "",
      "**Status:** Missing file (does not exist on disk yet)",
    }, "\n")
    return md, nil
  end

  local ok, file_lines = pcall(vim.fn.readfile, ref.path)
  if not ok or type(file_lines) ~= "table" then
    return string.format("### %s`%s`\n\nUnable to read file.", role_badge, display_path), nil
  end

  local total = #file_lines
  local s_line = math.max(1, math.min(total, ref.start_line or 1))
  local default_end = math.min(total, s_line + 14)
  local e_line = math.max(s_line, math.min(total, ref.end_line or default_end))
  if (e_line - s_line) > 20 then
    e_line = s_line + 20
  end

  local snippet = {}
  for i = s_line, e_line do
    table.insert(snippet, file_lines[i] or "")
  end

  local lang = lang_for_path(ref.path)
  local md_lines = {
    string.format("### %s`%s` (L%d–L%d of %d)", role_badge, display_path, s_line, e_line, total),
    "",
    "```" .. lang,
    table.concat(snippet, "\n"),
    "```",
  }

  local abs_path = vim.fn.fnamemodify(ref.path, ":p")
  local def_loc = {
    uri = vim.uri_from_fname(abs_path),
    range = {
      start = { line = s_line - 1, character = 0 },
      ["end"] = { line = s_line - 1, character = 0 },
    },
  }
  return table.concat(md_lines, "\n"), def_loc
end

--- Build markdown hover content for a heading anchor reference (`#slug`)
--- @param bufnr number
--- @param lines string[]
--- @param anchor string
--- @return string|nil markdown, table|nil def_loc
local function hover_for_anchor(bufnr, lines, anchor)
  local target_slug = (anchor or ""):lower():gsub("^#", "")
  if target_slug == "" then return nil, nil end

  local analysis = analyzer.analyze(bufnr)
  local matched_sec = nil
  for _, sec in ipairs((analysis and analysis.sections) or {}) do
    if slugify(sec.title) == target_slug or sec.title:lower():find(target_slug, 1, true) then
      matched_sec = sec
      break
    end
  end

  local heading_lnum = matched_sec and matched_sec.lnum or nil
  local heading_title = matched_sec and matched_sec.title or nil
  local heading_level = matched_sec and matched_sec.level or 1

  if not heading_lnum then
    for i, line in ipairs(lines) do
      local hashes, title = line:match("^(#+)%s+(.*)$")
      if title and (slugify(title) == target_slug or title:lower():find(target_slug, 1, true)) then
        heading_lnum = i
        heading_title = vim.trim(title)
        heading_level = #hashes
        break
      end
    end
  end

  if not heading_lnum then
    return string.format("### Section `#%s`\n\nAnchor target not found in current document.", target_slug), nil
  end

  local md = {
    string.format("### %s %s *(L%d)*", string.rep("#", math.min(3, heading_level)), heading_title, heading_lnum),
  }

  if matched_sec then
    local meta = {}
    local c = matched_sec.counts or {}
    if matched_sec.review_status and matched_sec.review_status ~= "UNREVIEWED" then
      table.insert(meta, "Review: **" .. matched_sec.review_status .. "**")
    end
    if (c.total_tasks or 0) > 0 then
      table.insert(meta, string.format("Tasks: %d/%d", c.checked or 0, c.total_tasks))
    end
    if (c.question or 0) > 0 then
      table.insert(meta, string.format("Questions: %d", c.question))
    end
    if (c.important or 0) > 0 then
      table.insert(meta, string.format("Blockers: %d", c.important))
    end
    if (c.risks or 0) > 0 then
      table.insert(meta, string.format("Risks: %d", c.risks))
    end
    if #meta > 0 then
      table.insert(md, "")
      table.insert(md, table.concat(meta, " · "))
    end
  end

  local end_l = (matched_sec and matched_sec.end_lnum) or math.min(#lines, heading_lnum + 10)
  local preview = {}
  for i = heading_lnum + 1, math.min(end_l, heading_lnum + 10) do
    local l = lines[i] or ""
    if vim.trim(l) ~= "" then
      table.insert(preview, l)
      if #preview >= 6 then break end
    end
  end
  if #preview > 0 then
    table.insert(md, "")
    table.insert(md, "---")
    table.insert(md, table.concat(preview, "\n"))
  end

  local buf_name = vim.api.nvim_buf_get_name(bufnr)
  local def_loc = buf_name ~= "" and {
    uri = vim.uri_from_fname(vim.fn.fnamemodify(buf_name, ":p")),
    range = {
      start = { line = heading_lnum - 1, character = 0 },
      ["end"] = { line = heading_lnum - 1, character = 0 },
    },
  } or {
    bufnr = bufnr,
    lnum = heading_lnum,
  }
  return table.concat(md, "\n"), def_loc
end

--- Build markdown hover content for a requirement / AC / TC ID (e.g. REQ-01, AC-02)
--- @param bufnr number
--- @param lines string[]
--- @param req_id string
--- @return string|nil markdown, table|nil def_loc
local function hover_for_requirement(bufnr, lines, req_id)
  local defs = index_requirements(bufnr, lines)
  local def = defs[req_id]
  local refs = find_all_occurrences(lines, req_id)
  if not def and #refs == 0 then
    return nil, nil
  end

  local md = {}
  if def then
    local sec = analyzer.get_section_at(bufnr, def.lnum)
    local sec_label = (sec and sec.title) and (" · Section `" .. sec.title .. "`") or ""
    table.insert(md, string.format("### `%s` — %s", def.id, def.title ~= "" and def.title or "Requirement"))
    table.insert(md, string.format("*Defined at L%d%s · %d reference(s) in spec*", def.lnum, sec_label, #refs))
    if #def.desc > 0 then
      table.insert(md, "")
      table.insert(md, table.concat(def.desc, " "))
    end
    if #def.impl_refs > 0 or #def.test_refs > 0 then
      table.insert(md, "")
      table.insert(md, "**Traceability:**")
      for _, im in ipairs(def.impl_refs) do
        local status = im.exists and "linked" or "MISSING"
        table.insert(md, string.format("- `@impl`: `%s` *(%s)*", im.target, status))
      end
      for _, te in ipairs(def.test_refs) do
        local status = te.exists and "linked" or "MISSING"
        table.insert(md, string.format("- `@test`: `%s` *(%s)*", te.target, status))
      end
    else
      table.insert(md, "")
      table.insert(md, "*No `@impl:` or `@test:` traceability links attached yet.*")
    end
  else
    table.insert(md, string.format("### `%s` *(referenced %d time(s))*", req_id, #refs))
    table.insert(md, "No explicit `**" .. req_id .. "**:` definition block found in this document.")
  end

  local def_loc = nil
  if def then
    local buf_name = vim.api.nvim_buf_get_name(bufnr)
    if buf_name ~= "" then
      def_loc = {
        uri = vim.uri_from_fname(vim.fn.fnamemodify(buf_name, ":p")),
        range = {
          start = { line = def.lnum - 1, character = 0 },
          ["end"] = { line = def.lnum - 1, character = 0 },
        },
      }
    else
      def_loc = { bufnr = bufnr, lnum = def.lnum }
    end
  end

  return table.concat(md, "\n"), def_loc
end

--- Build markdown hover content for a declared environment variable in spec tables
--- @param bufnr number
--- @param lines string[]
--- @param env_name string
--- @return string|nil markdown, table|nil def_loc
local function hover_for_env_var(bufnr, lines, env_name)
  local escaped = env_name:gsub("([^%w])", "%%%1")
  local decl_lnum = nil
  local decl_desc = nil
  local decl_default = nil

  for i, line in ipairs(lines) do
    if line:match("^%s*|") and line:find("`" .. env_name .. "`", 1, true) then
      local cells = {}
      for cell in line:gmatch("|([^|]+)") do
        local trimmed = vim.trim(cell)
        if trimmed ~= "" then
          table.insert(cells, trimmed)
        end
      end
      if #cells >= 2 and cells[1]:find(escaped) then
        decl_lnum = i
        decl_desc = cells[2]
        decl_default = cells[3]
        break
      end
    end
  end

  if not decl_lnum then
    return nil, nil
  end

  local refs = find_all_occurrences(lines, env_name)
  local md = {
    string.format("### Env Var `%s` *(L%d)*", env_name, decl_lnum),
    "",
    decl_desc or "",
  }
  if decl_default and decl_default ~= "" then
    table.insert(md, "")
    table.insert(md, "**Default:** " .. decl_default)
  end
  table.insert(md, "")
  table.insert(md, string.format("*Referenced %d time(s) in spec*", #refs))

  local buf_name = vim.api.nvim_buf_get_name(bufnr)
  local def_loc = buf_name ~= "" and {
    uri = vim.uri_from_fname(vim.fn.fnamemodify(buf_name, ":p")),
    range = {
      start = { line = decl_lnum - 1, character = 0 },
      ["end"] = { line = decl_lnum - 1, character = 0 },
    },
  } or { bufnr = bufnr, lnum = decl_lnum }

  return table.concat(md, "\n"), def_loc
end

--- Resolve hover markdown and definition location for spec cross-reference at (lnum, col)
--- @param bufnr number
--- @param lnum number 1-indexed line
--- @param col number 1-indexed byte column
--- @return table|nil result { kind, markdown, definition, range = { start_col, end_col } }
function M.resolve_at(bufnr, lnum, col)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then return nil end

  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local line = lines[lnum] or ""
  if line == "" then return nil end

  -- 1. Specific @impl: / @test: tag under cursor
  local tag_ref = find_trace_tag_at(line, col, bufnr)
  if tag_ref then
    local md, def_loc = hover_for_file(tag_ref)
    return {
      kind = "trace_ref",
      markdown = md,
      definition = def_loc,
      range = { lnum = lnum, start_col = tag_ref.s_col, end_col = tag_ref.e_col },
    }
  end

  -- 2. Standard Markdown link, #anchor, or inline code file path
  local ref = link_tool.get_reference_at(bufnr, lnum, col)
  if ref then
    if ref.kind == "anchor" then
      local md, def_loc = hover_for_anchor(bufnr, lines, ref.anchor)
      if md then
        return { kind = "anchor", markdown = md, definition = def_loc }
      end
    elseif ref.kind == "file" then
      local md, def_loc = hover_for_file(ref)
      return { kind = "file", markdown = md, definition = def_loc }
    elseif ref.kind == "url" then
      local md = string.format("### External Link\n\n`%s`\n\n*Press `<leader>ml` or `<CR>` to open in browser.*", ref.raw)
      return { kind = "url", markdown = md, definition = nil }
    end
  end

  -- 3. Requirement / AC / TC / API ID under cursor (e.g. REQ-01, AC-02, TC-01)
  local req_id, rs, re = find_token_at(line, col, "%f[%w_%-](%u[%u%d]+[%-%_]%d+)%f[^%w_%-]")
  if req_id then
    local md, def_loc = hover_for_requirement(bufnr, lines, req_id)
    if md then
      return {
        kind = "requirement",
        id = req_id,
        markdown = md,
        definition = def_loc,
        range = { lnum = lnum, start_col = rs, end_col = re },
      }
    end
  end

  -- 4. Declared Environment Variable under cursor (e.g. SUPER_MARKDOWN_RENDERER)
  local env_name, es, ee = find_token_at(line, col, "%f[%w_](%u[%u%d]+_[%u%d_]+)%f[^%w_]")
  if env_name then
    local md, def_loc = hover_for_env_var(bufnr, lines, env_name)
    if md then
      return {
        kind = "env_var",
        id = env_name,
        markdown = md,
        definition = def_loc,
        range = { lnum = lnum, start_col = es, end_col = ee },
      }
    end
  end

  return nil
end

--- Resolve LSP TextDocumentPositionParams to (bufnr, lnum_1, col_1)
local function resolve_lsp_position(params)
  if not params or not params.textDocument or not params.position then
    return nil, nil, nil
  end
  local uri = params.textDocument.uri
  local bufnr = nil
  if uri and uri ~= "" then
    local ok, b = pcall(vim.uri_to_bufnr, uri)
    if ok and b and vim.api.nvim_buf_is_valid(b) and vim.api.nvim_buf_is_loaded(b) then
      bufnr = b
    end
  end
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local lnum = (params.position.line or 0) + 1
  local col = (params.position.character or 0) + 1
  return bufnr, lnum, col
end

--- Create in-process Neovim LSP server factory for `vim.lsp.start`
--- @return function
local function create_server_cmd()
  return function(dispatchers)
    local closing = false
    local req_id = 0

    local server = {}

    function server.request(method, params, callback)
      req_id = req_id + 1
      if method == "initialize" then
        callback(nil, {
          capabilities = {
            hoverProvider = true,
            definitionProvider = true,
          },
          serverInfo = {
            name = SERVER_NAME,
            version = "1.0.0",
          },
        })
        return true, req_id
      elseif method == "shutdown" then
        callback(nil, vim.NIL)
        return true, req_id
      elseif method == "textDocument/hover" then
        local bufnr, lnum, col = resolve_lsp_position(params)
        local res = bufnr and M.resolve_at(bufnr, lnum, col) or nil
        if res and res.markdown then
          local payload = {
            contents = {
              kind = "markdown",
              value = res.markdown,
            },
          }
          if res.range then
            payload.range = {
              start = { line = res.range.lnum - 1, character = math.max(0, res.range.start_col - 1) },
              ["end"] = { line = res.range.lnum - 1, character = math.max(0, res.range.end_col) },
            }
          end
          callback(nil, payload)
        else
          callback(nil, vim.NIL)
        end
        return true, req_id
      elseif method == "textDocument/definition" then
        local bufnr, lnum, col = resolve_lsp_position(params)
        local res = bufnr and M.resolve_at(bufnr, lnum, col) or nil
        if res and res.definition and res.definition.uri then
          callback(nil, res.definition)
        else
          callback(nil, vim.NIL)
        end
        return true, req_id
      end

      callback(nil, vim.NIL)
      return true, req_id
    end

    function server.notify(method, _)
      if method == "exit" then
        closing = true
        if dispatchers and dispatchers.on_exit then
          dispatchers.on_exit(0, 0)
        end
      end
      return true
    end

    function server.is_closing()
      return closing
    end

    function server.terminate()
      closing = true
    end

    return server
  end
end

--- Attach the in-process spec cross-reference LSP to a markdown buffer
--- @param bufnr number|nil
--- @return number|nil client_id
function M.attach(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then return nil end
  if not (config.options and config.options.spec and config.options.spec.lsp_hover ~= false) then
    return nil
  end
  if not (vim.lsp and vim.lsp.start) then
    return nil
  end

  -- Avoid duplicate client attachment on the same buffer
  local existing = vim.lsp.get_clients({ bufnr = bufnr, name = SERVER_NAME })
  if existing and #existing > 0 then
    attached_bufs[bufnr] = existing[1].id
    return existing[1].id
  end

  local buf_name = vim.api.nvim_buf_get_name(bufnr)
  local root_dir = (buf_name ~= "" and vim.fs.dirname(buf_name)) or vim.fn.getcwd()

  local ok, client_id = pcall(vim.lsp.start, {
    name = SERVER_NAME,
    cmd = create_server_cmd(),
    root_dir = root_dir,
  }, {
    bufnr = bufnr,
    reuse_client = function(client, cfg)
      return client.name == cfg.name and client.config.root_dir == cfg.root_dir
    end,
  })
  if ok and client_id then
    attached_bufs[bufnr] = client_id
    return client_id
  end
  return nil
end

--- Detach the in-process LSP from a buffer (or stop client if no buffers left)
--- @param bufnr number|nil
function M.detach(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local cid = attached_bufs[bufnr]
  attached_bufs[bufnr] = nil
  if cid and vim.api.nvim_buf_is_valid(bufnr) and vim.lsp and vim.lsp.buf_is_attached and vim.lsp.buf_is_attached(bufnr, cid) then
    pcall(vim.lsp.buf_detach_client, bufnr, cid)
  end
end

--- Directly display a floating hover card for the spec cross-reference under cursor
--- @param bufnr number|nil
--- @param lnum number|nil
--- @param col number|nil
--- @return table|nil { buf, win, resolved }
function M.hover(bufnr, lnum, col)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local cur = vim.api.nvim_win_get_cursor(0)
  lnum = lnum or cur[1]
  col = col or (cur[2] + 1)

  local resolved = M.resolve_at(bufnr, lnum, col)
  if not resolved or not resolved.markdown then
    vim.notify("SuperMarkdown Hover: No spec cross-reference under cursor", vim.log.levels.INFO)
    return nil
  end

  local lines = vim.split(resolved.markdown, "\n", { plain = true })
  local fbuf, fwin = vim.lsp.util.open_floating_preview(lines, "markdown", {
    border = "rounded",
    focus_id = "super_markdown_spec_hover",
    max_width = math.min(84, math.max(40, vim.o.columns - 8)),
    max_height = math.min(24, math.max(8, vim.o.lines - 6)),
    title = " 󰋽 Spec Cross-Reference ",
    title_pos = "center",
  })
  return { buf = fbuf, win = fwin, resolved = resolved }
end

return M
