local config = require("super-markdown.config")
local highlights = require("super-markdown.highlights")
local tables = require("super-markdown.render.tables")
local ascii = require("super-markdown.mermaid.ascii")
local analyzer = require("super-markdown.spec.analyzer")
local link_tool = require("super-markdown.tools.link")

local M = {}

local preview_win = nil
local preview_buf = nil
local source_buf = nil
local source_win = nil
local tab_previews = {}
local augroup_id = nil
local global_augroup_id = nil
local buffer_augroup_id = nil
local debounce_timer = nil
local auto_refresh_timer = nil
local file_watch_state = {}
local source_to_preview = {}
local preview_to_source = {}
local current_out_meta = {}
local mermaid_cache = {}
local mermaid_zoom = 1.0

function M.get_mermaid_zoom()
  return mermaid_zoom
end

function M.zoom_mermaid(delta)
  mermaid_zoom = math.max(0.5, math.min(3.0, math.floor((mermaid_zoom + (delta or 0.25)) * 100 + 0.5) / 100))
  M.refresh(true)
  vim.notify(string.format("SuperMarkdown: Viewer Mermaid Zoom ➔ %d%%", math.floor(mermaid_zoom * 100 + 0.5)), vim.log.levels.INFO)
end

function M.reset_mermaid_zoom()
  mermaid_zoom = 1.0
  M.refresh(true)
  vim.notify("SuperMarkdown: Viewer Mermaid Zoom ➔ 100%", vim.log.levels.INFO)
end

local function find_mermaid_at_preview_cursor()
  if not (preview_win and vim.api.nvim_win_is_valid(preview_win)) then
    return nil
  end
  local p_row = vim.api.nvim_win_get_cursor(preview_win)[1]
  local meta = current_out_meta and current_out_meta[p_row]
  if meta and meta.mermaid_code then
    return meta.mermaid_code, meta.mermaid_index, meta.mermaid_png
  end
  -- Otherwise search nearest mermaid block in source_buf
  if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
    local mermaid_init = require("super-markdown.mermaid")
    local blocks = mermaid_init.get_blocks(source_buf)
    if #blocks > 0 then
      local s_line = (preview_to_source and preview_to_source[p_row]) or 1
      local best = blocks[1]
      local best_dist = math.abs(s_line - best.start_lnum)
      for idx = 2, #blocks do
        local d = math.abs(s_line - blocks[idx].start_lnum)
        if d < best_dist then
          best_dist = d
          best = blocks[idx]
        end
      end
      return best.code, best.index, nil
    end
  end
  return nil
end
local is_syncing = false
local last_synced_s_top = nil
local last_synced_s_cursor = nil
local last_synced_p_top = nil
local last_synced_p_cursor = nil
local NS_ID = vim.api.nvim_create_namespace("super_markdown_preview_pane")

local function sync_active_tab_state()
  local tab = vim.api.nvim_get_current_tabpage()
  local tp = tab_previews[tab]
  if tp and tp.preview_win and vim.api.nvim_win_is_valid(tp.preview_win) and vim.api.nvim_win_get_tabpage(tp.preview_win) == tab then
    preview_win = tp.preview_win
    preview_buf = tp.preview_buf
    source_buf = tp.source_buf
    source_win = tp.source_win
  else
    if preview_win and not (vim.api.nvim_win_is_valid(preview_win) and vim.api.nvim_win_get_tabpage(preview_win) == tab) then
      preview_win = nil
      preview_buf = nil
      source_buf = nil
      source_win = nil
    end
  end
end

function M.is_open()
  sync_active_tab_state()
  local tab = vim.api.nvim_get_current_tabpage()
  local tp = tab_previews[tab]
  local win = (tp and tp.preview_win) or preview_win
  return win ~= nil
    and vim.api.nvim_win_is_valid(win)
    and vim.api.nvim_win_get_tabpage(win) == tab
end

function M.get_window()
  sync_active_tab_state()
  return (preview_win and vim.api.nvim_win_is_valid(preview_win)) and preview_win or nil
end

function M.get_buffer()
  sync_active_tab_state()
  return (preview_buf and vim.api.nvim_buf_is_valid(preview_buf)) and preview_buf or nil
end

function M.get_source_buf()
  sync_active_tab_state()
  if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
    return source_buf
  end
  return nil
end

function M.get_line_maps()
  return source_to_preview, preview_to_source
end

--- Strips raw inline markdown formatting (`**bold**`, `*italic*`, `` `code` ``, `~~strike~~`, `[text](url)`, `\|`)
--- and returns the clean rendered string plus a list of byte-range highlight spans: `{ col_start, col_end, hl_group }` (0-indexed).
function M.format_inline(raw)
  local out = {}
  local out_len = 0
  local spans = {}
  local i = 1
  local len = #raw

  local function append(str, hl)
    if #str == 0 then return end
    local s_col = out_len
    table.insert(out, str)
    out_len = out_len + #str
    if hl then
      table.insert(spans, { s_col, out_len, hl })
    end
  end

  while i <= len do
    local ch = raw:sub(i, i)

    -- 1. Escaped character: \| \* \` etc.
    if ch == "\\" and i < len then
      append(raw:sub(i + 1, i + 1), nil)
      i = i + 2

    -- 2. Image or Link: ![alt](url) or [text](url)
    elseif (ch == "!" and raw:sub(i + 1, i + 1) == "[") or ch == "[" then
      local is_img = (ch == "!")
      local bracket_start = is_img and (i + 1) or i
      local s_end, e_end, text, _ = raw:find("^%[([^%]]+)%]%(([^%)]+)%)", bracket_start)
      if s_end then
        local icon = is_img and "󰥶 " or ((config.options.render.links and config.options.render.links.icon) or "󰌹 ")
        local clean_text, inner_spans = M.format_inline(text)
        local base = out_len + #icon
        append(icon .. clean_text, "SuperMarkdownLink")
        for _, sp in ipairs(inner_spans) do
          table.insert(spans, { base + sp[1], base + sp[2], sp[3] })
        end
        i = e_end + 1
      else
        append(ch, nil)
        i = i + 1
      end

    -- 3. Inline code span: `code` or ``code``
    elseif ch == "`" then
      local ticks = 1
      while i + ticks <= len and raw:sub(i + ticks, i + ticks) == "`" do
        ticks = ticks + 1
      end
      local close_pat = string.rep("`", ticks)
      local c_start, c_end = raw:find(close_pat, i + ticks, true)
      if c_start then
        local code_inner = raw:sub(i + ticks, c_start - 1)
        code_inner = code_inner:gsub("\\|", "|")
        append(code_inner, "SuperMarkdownInlineCode")
        i = c_end + 1
      else
        append(close_pat, nil)
        i = i + ticks
      end

    -- 4. Bold + Italic: ***text***
    elseif raw:sub(i, i + 2) == "***" then
      local c_start, c_end = raw:find("***", i + 3, true)
      if c_start then
        local inner, inner_spans = M.format_inline(raw:sub(i + 3, c_start - 1))
        local base = out_len
        append(inner, "SuperMarkdownBold")
        table.insert(spans, { base, out_len, "SuperMarkdownItalic" })
        for _, sp in ipairs(inner_spans) do
          table.insert(spans, { base + sp[1], base + sp[2], sp[3] })
        end
        i = c_end + 1
      else
        append("***", nil)
        i = i + 3
      end

    -- 5. Bold: **text** or __text__
    elseif raw:sub(i, i + 1) == "**" or raw:sub(i, i + 1) == "__" then
      local delim = raw:sub(i, i + 1)
      local c_start, c_end = raw:find(delim, i + 2, true)
      if c_start then
        local inner, inner_spans = M.format_inline(raw:sub(i + 2, c_start - 1))
        local base = out_len
        append(inner, "SuperMarkdownBold")
        for _, sp in ipairs(inner_spans) do
          table.insert(spans, { base + sp[1], base + sp[2], sp[3] })
        end
        i = c_end + 1
      else
        append(delim, nil)
        i = i + 2
      end

    -- 6. Strikethrough: ~~text~~
    elseif raw:sub(i, i + 1) == "~~" then
      local c_start, c_end = raw:find("~~", i + 2, true)
      if c_start then
        local inner, inner_spans = M.format_inline(raw:sub(i + 2, c_start - 1))
        local base = out_len
        append(inner, "SuperMarkdownCheckboxCanceled")
        for _, sp in ipairs(inner_spans) do
          table.insert(spans, { base + sp[1], base + sp[2], sp[3] })
        end
        i = c_end + 1
      else
        append("~~", nil)
        i = i + 2
      end

    -- 7. Italic: *text* or _text_ (only when not followed by space)
    elseif (ch == "*" or ch == "_") and raw:sub(i + 1, i + 1) ~= " " and raw:sub(i + 1, i + 1) ~= "" then
      local pat = (ch == "*") and "^%*([^%*]+)%*" or "^_([^_]+)_"
      local c_start, c_end, inner_raw = raw:find(pat, i)
      local prev_ch = (i > 1) and raw:sub(i - 1, i - 1) or ""
      if c_start == i and not (ch == "_" and prev_ch:match("[%w]")) then
        local inner, inner_spans = M.format_inline(inner_raw)
        local base = out_len
        append(inner, "SuperMarkdownItalic")
        for _, sp in ipairs(inner_spans) do
          table.insert(spans, { base + sp[1], base + sp[2], sp[3] })
        end
        i = c_end + 1
      else
        append(ch, nil)
        i = i + 1
      end

    else
      append(ch, nil)
      i = i + 1
    end
  end

  local final_str = table.concat(out)

  -- Highlight Requirement IDs (REQ-01, FR-01, etc.)
  local search_pos = 1
  while true do
    local s, e, req_id = final_str:find("([A-Z][A-Z0-9]?[A-Z0-9]?%-%d+)", search_pos)
    if not s then break end
    local prefix = req_id:match("^([A-Z]+)%-")
    if prefix == "REQ" or prefix == "FR" or prefix == "NFR" or prefix == "SEC" or prefix == "TC" or prefix == "UC" then
      table.insert(spans, { s - 1, e, "SuperMarkdownSpecReqId" })
    end
    search_pos = e + 1
  end

  -- Highlight @impl: and @test: traceability tags
  for _, role in ipairs({ "impl", "test" }) do
    local s, e = final_str:find("@" .. role .. "%s*:%s*[^%s,`%)%]]+")
    if s and e then
      local hl = (role == "test") and "SuperMarkdownSpecBadgeTest" or "SuperMarkdownSpecBadgeImpl"
      table.insert(spans, { s - 1, e, hl })
    end
  end

  return final_str, spans
end

local TS_LANG_ALIASES = {
  sh = "bash",
  zsh = "bash",
  shell = "bash",
  console = "bash",
  js = "javascript",
  jsx = "javascript",
  ts = "typescript",
  tsx = "tsx",
  py = "python",
  yml = "yaml",
  md = "markdown",
  rs = "rust",
  golang = "go",
  ["c++"] = "cpp",
  cxx = "cpp",
  hpp = "cpp",
  h = "c",
}

local TS_CAPTURE_FALLBACK = {
  keyword = "SuperMarkdownMermaidKeyword",
  ["function"] = "SuperMarkdownH1",
  method = "SuperMarkdownH1",
  string = "SuperMarkdownMermaidString",
  character = "SuperMarkdownMermaidString",
  comment = "SuperMarkdownMermaidComment",
  number = "SuperMarkdownMermaidNumber",
  float = "SuperMarkdownMermaidNumber",
  boolean = "SuperMarkdownMermaidNumber",
  constant = "SuperMarkdownMermaidNumber",
  type = "SuperMarkdownMermaidType",
  constructor = "SuperMarkdownMermaidType",
  operator = "SuperMarkdownMermaidArrow",
  property = "SuperMarkdownH2",
  field = "SuperMarkdownH2",
  variable = "SuperMarkdownBold",
  parameter = "SuperMarkdownMermaidNodeId",
  tag = "SuperMarkdownMermaidKeyword",
  attribute = "SuperMarkdownMermaidNodeId",
  punctuation = "SuperMarkdownTableBorder",
}

local function resolve_capture_hl(cap_name, ts_lang)
  local prefix = cap_name:match("^([^%.]+)") or cap_name
  if TS_CAPTURE_FALLBACK[prefix] then
    return TS_CAPTURE_FALLBACK[prefix]
  end
  local lang_hl = "@" .. cap_name .. "." .. ts_lang
  if vim.fn.hlexists(lang_hl) == 1 then
    return lang_hl
  end
  local base_hl = "@" .. cap_name
  if vim.fn.hlexists(base_hl) == 1 then
    return base_hl
  end
  return nil
end

local LEXICAL_KEYWORDS = {
  ["local"] = true, ["function"] = true, ["return"] = true, ["if"] = true, ["then"] = true,
  ["else"] = true, ["elseif"] = true, ["end"] = true, ["for"] = true, ["in"] = true,
  ["do"] = true, ["while"] = true, ["repeat"] = true, ["until"] = true, ["break"] = true,
  ["continue"] = true, ["def"] = true, ["class"] = true, ["import"] = true, ["from"] = true,
  ["as"] = true, ["pass"] = true, ["yield"] = true, ["async"] = true, ["await"] = true,
  ["with"] = true, ["try"] = true, ["except"] = true, ["finally"] = true, ["raise"] = true,
  ["const"] = true, ["let"] = true, ["var"] = true, ["export"] = true, ["default"] = true,
  ["new"] = true, ["typeof"] = true, ["instanceof"] = true, ["switch"] = true, ["case"] = true,
  ["fn"] = true, ["pub"] = true, ["mut"] = true, ["struct"] = true, ["enum"] = true,
  ["impl"] = true, ["trait"] = true, ["use"] = true, ["mod"] = true, ["match"] = true,
  ["where"] = true, ["crate"] = true, ["self"] = true, ["super"] = true, ["func"] = true,
  ["package"] = true, ["defer"] = true, ["go"] = true, ["select"] = true, ["interface"] = true,
  ["public"] = true, ["private"] = true, ["protected"] = true, ["static"] = true, ["final"] = true,
  ["abstract"] = true, ["extends"] = true, ["implements"] = true, ["throws"] = true, ["throw"] = true,
  ["record"] = true, ["synchronized"] = true, ["volatile"] = true, ["this"] = true,
  ["type"] = true, ["SELECT"] = true, ["FROM"] = true, ["WHERE"] = true, ["INSERT"] = true,
  ["INTO"] = true, ["VALUES"] = true, ["UPDATE"] = true, ["SET"] = true, ["DELETE"] = true,
  ["JOIN"] = true, ["LEFT"] = true, ["INNER"] = true, ["ON"] = true, ["GROUP"] = true,
  ["BY"] = true, ["ORDER"] = true, ["LIMIT"] = true, ["CREATE"] = true, ["TABLE"] = true,
  ["AND"] = true, ["OR"] = true, ["NOT"] = true, ["NULL"] = true, ["PRIMARY"] = true, ["KEY"] = true,
}

local LEXICAL_LITERALS = {
  ["true"] = true, ["false"] = true, ["nil"] = true, ["null"] = true,
  ["True"] = true, ["False"] = true, ["None"] = true, ["undefined"] = true,
}

local LEXICAL_TYPES = {
  ["string"] = true, ["number"] = true, ["boolean"] = true, ["table"] = true, ["any"] = true,
  ["void"] = true, ["int"] = true, ["long"] = true, ["short"] = true, ["byte"] = true,
  ["float"] = true, ["double"] = true, ["char"] = true,
  ["bool"] = true, ["usize"] = true, ["isize"] = true, ["u8"] = true, ["u16"] = true,
  ["u32"] = true, ["u64"] = true, ["i8"] = true, ["i16"] = true, ["i32"] = true, ["i64"] = true,
  ["f32"] = true, ["f64"] = true, ["str"] = true, ["String"] = true, ["Vec"] = true,
  ["Option"] = true, ["Result"] = true, ["Map"] = true, ["List"] = true, ["Dict"] = true,
  ["INT"] = true, ["INTEGER"] = true, ["VARCHAR"] = true, ["TEXT"] = true, ["BOOLEAN"] = true,
  ["TIMESTAMP"] = true, ["SERIAL"] = true, ["UUID"] = true, ["JSONB"] = true,
}

--- Lexical fallback syntax highlighter for a single line of code (returns 0-indexed spans relative to line)
local function highlight_code_line_lexical(line, lang)
  local spans = {}
  local n = #line

  -- 1. Check full/trailing line comments (--, //, #)
  local c_start = nil
  if lang == "lua" or lang == "sql" then
    c_start = line:find("%-%-")
  elseif lang == "python" or lang == "bash" or lang == "sh" or lang == "zsh" or lang == "yaml" or lang == "toml" then
    c_start = line:find("#")
  else
    c_start = line:find("//") or line:find("#")
  end

  local code_end = c_start and (c_start - 1) or n

  -- 2. Highlight YAML/JSON/TOML key before colon/equals
  local k_s, k_e = line:find("^%s*([%w_%-%.\"']+)%s*:")
  if k_s and k_e and k_e <= code_end then
    local colon = line:find(":", k_s, true)
    if colon then
      table.insert(spans, { k_s - 1, colon - 1, "SuperMarkdownH2" })
    end
  end

  -- 3. Scan tokens up to comment start
  local idx = 1
  while idx <= code_end do
    local ch = line:sub(idx, idx)

    if ch == '"' or ch == "'" or ch == "`" then
      local q = ch
      local j = idx + 1
      while j <= code_end do
        local cj = line:sub(j, j)
        if cj == "\\" then
          j = j + 2
        elseif cj == q then
          j = j + 1
          break
        else
          j = j + 1
        end
      end
      table.insert(spans, { idx - 1, math.min(j - 1, code_end), "SuperMarkdownMermaidString" })
      idx = j
    elseif ch == "@" and line:sub(idx + 1, idx + 1):match("[%a_]") then
      local _, ann_e = line:find("^@[%a_][%w_]*", idx)
      if ann_e then
        table.insert(spans, { idx - 1, math.min(ann_e, code_end), "SuperMarkdownMermaidNodeId" })
        idx = ann_e + 1
      else
        idx = idx + 1
      end
    elseif ch:match("%d") and (idx == 1 or not line:sub(idx - 1, idx - 1):match("[%w_]")) then
      local _, num_e = line:find("^[%da-fA-FxX%.L]+", idx)
      if num_e then
        table.insert(spans, { idx - 1, math.min(num_e, code_end), "SuperMarkdownMermaidNumber" })
        idx = num_e + 1
      else
        idx = idx + 1
      end
    elseif ch:match("[%a_]") then
      local _, id_e, word = line:find("^([%a_][%w_]*)", idx)
      if id_e and word then
        local next_ch = line:sub(id_e + 1, id_e + 1)
        if LEXICAL_KEYWORDS[word] then
          table.insert(spans, { idx - 1, id_e, "SuperMarkdownMermaidKeyword" })
        elseif LEXICAL_LITERALS[word] then
          table.insert(spans, { idx - 1, id_e, "SuperMarkdownMermaidNumber" })
        elseif LEXICAL_TYPES[word] or word:match("^[A-Z][%w_]*$") then
          table.insert(spans, { idx - 1, id_e, "SuperMarkdownMermaidType" })
        elseif next_ch == "(" then
          table.insert(spans, { idx - 1, id_e, "SuperMarkdownH1" })
        end
        idx = id_e + 1
      else
        idx = idx + 1
      end
    elseif ch:match("[=%+%-%*/<>!&|:]") then
      local _, op_e = line:find("^[=%+%-%*/<>!&|:]+", idx)
      if op_e then
        table.insert(spans, { idx - 1, math.min(op_e, code_end), "SuperMarkdownMermaidArrow" })
        idx = op_e + 1
      else
        idx = idx + 1
      end
    else
      idx = idx + 1
    end
  end

  if c_start then
    table.insert(spans, { c_start - 1, n, "SuperMarkdownMermaidComment" })
  end

  return spans
end

local _ts_query_cache = {} -- ts_lang -> query|false
local _code_span_cache = {} -- cache_key -> line_spans

--- Highlights a multi-line code block using Treesitter if available, falling back to lexical tokens.
--- Returns a table mapping 1-indexed line number -> list of `{ start_col, end_col, hl_group }` (0-indexed relative to code line).
local function highlight_code_block(code_lines, lang)
  local line_spans = {}
  for idx = 1, #code_lines do
    line_spans[idx] = {}
  end
  if #code_lines == 0 then
    return line_spans
  end

  local ts_lang = TS_LANG_ALIASES[lang] or lang
  local code_str = table.concat(code_lines, "\n")
  local cache_key = (ts_lang or "") .. "\0" .. code_str
  if _code_span_cache[cache_key] then
    return _code_span_cache[cache_key]
  end

  local used_ts = false

  if ts_lang and ts_lang ~= "" then
    local query = _ts_query_cache[ts_lang]
    if query == nil then
      local ok_q, q = pcall(vim.treesitter.query.get, ts_lang, "highlights")
      query = (ok_q and q) or false
      _ts_query_cache[ts_lang] = query
    end
    if query then
      local ok_p, parser = pcall(vim.treesitter.get_string_parser, code_str, ts_lang)
      if ok_p and parser then
        local ok_t, trees = pcall(function() return parser:parse() end)
        if ok_t and trees and trees[1] then
          local root = trees[1]:root()
          for id, node in query:iter_captures(root, code_str, 0, -1) do
            local cap = query.captures[id]
            if cap and cap ~= "spell" and cap ~= "nospell" then
              local hl = resolve_capture_hl(cap, ts_lang)
              if hl then
                local sr, sc, er, ec = node:range()
                for r = sr, er do
                  local l_idx = r + 1
                  if line_spans[l_idx] then
                    local line_len = #code_lines[l_idx]
                    local s_c = (r == sr) and sc or 0
                    local e_c = (r == er) and ec or line_len
                    if e_c > s_c then
                      table.insert(line_spans[l_idx], { s_c, math.min(line_len, e_c), hl })
                      used_ts = true
                    end
                  end
                end
              end
            end
          end
        end
      end
    end
  end

  if not used_ts then
    for idx, c_line in ipairs(code_lines) do
      line_spans[idx] = highlight_code_line_lexical(c_line, ts_lang)
    end
  end

  _code_span_cache[cache_key] = line_spans
  return line_spans
end

--- Highlights a rendered ASCII Mermaid diagram line (`"  │ " .. d_line`) with distinct box, arrow, label & header colors
local function highlight_mermaid_diagram_line(padded_d)
  local spans = {
    { 0, 6, "SuperMarkdownCodeBorder" },
  }
  local len = #padded_d
  local i = 7
  while i <= len do
    -- Box drawing borders: ┌ ─ ┬ ┐ │ ├ ┼ ┤ └ ┴ ┘ ╭ ╮ ╰ ╯ ╔ ═ ╗ ║ ╚ ╝
    local b3 = padded_d:sub(i, i + 2)
    if
      b3 == "┌" or b3 == "─" or b3 == "┬" or b3 == "┐"
      or b3 == "│" or b3 == "├" or b3 == "┼" or b3 == "┤"
      or b3 == "└" or b3 == "┴" or b3 == "┘"
      or b3 == "╭" or b3 == "╮" or b3 == "╰" or b3 == "╯"
      or b3 == "╔" or b3 == "═" or b3 == "╗" or b3 == "║" or b3 == "╚" or b3 == "╝"
      or b3 == "◇" or b3 == "╱" or b3 == "╲" or b3 == "┈" or b3 == "┄"
      or b3 == "┼"
    then
      table.insert(spans, { i - 1, i + 2, "SuperMarkdownMermaidType" })
      i = i + 3
    elseif
      b3 == "▶" or b3 == "◀" or b3 == "▲" or b3 == "▼"
      or b3 == "●" or b3 == "○" or b3 == "◉" or b3 == "⟲"
      or b3 == "╌" or b3 == "█" or b3 == "░"
    then
      table.insert(spans, { i - 1, i + 2, "SuperMarkdownMermaidArrow" })
      i = i + 3
    else
      local ch = padded_d:sub(i, i)
      if ch == "[" then
        local c_e = padded_d:find("%]", i + 1)
        if c_e then
          table.insert(spans, { i - 1, c_e, "SuperMarkdownMermaidEdgeLabel" })
          i = c_e + 1
        else
          i = i + 1
        end
      elseif ch == ":" then
        table.insert(spans, { i - 1, i, "SuperMarkdownMermaidArrow" })
        i = i + 1
      elseif ch ~= " " then
        local s_e = i
        while s_e <= len do
          local nb3 = padded_d:sub(s_e, s_e + 2)
          local nch = padded_d:sub(s_e, s_e)
          if
            nb3 == "┌" or nb3 == "─" or nb3 == "┬" or nb3 == "┐"
            or nb3 == "│" or nb3 == "├" or nb3 == "┼" or nb3 == "┤"
            or nb3 == "└" or nb3 == "┴" or nb3 == "┘"
            or nb3 == "╭" or nb3 == "╮" or nb3 == "╰" or nb3 == "╯"
            or nb3 == "╔" or nb3 == "═" or nb3 == "╗" or nb3 == "║" or nb3 == "╚" or nb3 == "╝"
            or nb3 == "◇" or nb3 == "╱" or nb3 == "╲" or nb3 == "┈" or nb3 == "┄"
            or nb3 == "▶" or nb3 == "◀" or nb3 == "▲" or nb3 == "▼"
            or nb3 == "●" or nb3 == "○" or nb3 == "◉" or nb3 == "⟲"
            or nb3 == "╌" or nb3 == "█" or nb3 == "░"
            or nch == "["
          then
            break
          end
          s_e = s_e + 1
        end
        table.insert(spans, { i - 1, s_e - 1, "SuperMarkdownMermaidNodeLabel" })
        i = s_e
      else
        i = i + 1
      end
    end
  end
  return spans
end

--- Renders a contiguous Markdown table block into pure Unicode box-drawn lines with inline spans
local function compile_table_block(src_lines, start_idx, end_idx, opts)
  local hl_border = (opts and opts.hl) or "SuperMarkdownTableBorder"
  local hl_header = (opts and opts.header_hl) or "SuperMarkdownTableHeader"
  local c = (opts and opts.corners) or {
    top_left = "┌", top_mid = "┬", top_right = "┐",
    mid_left = "├", mid_mid = "┼", mid_right = "┤",
    bot_left = "└", bot_mid = "┴", bot_right = "┘",
  }
  local head_sep = (opts and opts.head_sep) or "─"
  local vertical = (opts and opts.vertical) or "│"

  local rows = {}
  local sep_row_idx = nil
  local num_cols = 0

  for idx = start_idx, end_idx do
    local line = src_lines[idx]
    local is_sep = tables.is_table_separator(line)
    if is_sep and not sep_row_idx then
      sep_row_idx = #rows + 1
    end

    local pipes = tables.find_unescaped_pipes(line)
    local cells = {}
    for i = 1, #pipes - 1 do
      local raw_c = vim.trim(line:sub(pipes[i] + 1, pipes[i + 1] - 1))
      if is_sep then
        table.insert(cells, { text = raw_c, width = vim.fn.strdisplaywidth(raw_c), spans = {} })
      else
        local clean, sp = M.format_inline(raw_c)
        table.insert(cells, {
          text = clean,
          width = vim.fn.strdisplaywidth(clean),
          spans = sp,
        })
      end
    end
    if #cells > num_cols then
      num_cols = #cells
    end
    table.insert(rows, { src_lnum = idx, is_sep = is_sep, cells = cells })
  end

  if num_cols == 0 then
    return {}, {}
  end

  local aligns = {}
  if sep_row_idx and rows[sep_row_idx] then
    for i = 1, num_cols do
      local cell = rows[sep_row_idx].cells[i]
      local t = cell and cell.text or ""
      local l_col = t:sub(1, 1) == ":"
      local r_col = t:sub(-1) == ":"
      aligns[i] = (l_col and r_col and "center") or (r_col and "right") or "left"
    end
  else
    for i = 1, num_cols do aligns[i] = "left" end
  end

  local col_widths = {}
  for i = 1, num_cols do col_widths[i] = 3 end
  for _, r in ipairs(rows) do
    if not r.is_sep then
      for i = 1, num_cols do
        local cell = r.cells[i]
        if cell and cell.width > col_widths[i] then
          col_widths[i] = cell.width
        end
      end
    end
  end

  local out_lines = {}
  local out_meta = {} -- { src_lnum = number, spans = {}, line_hl = nil }

  -- 1. Top border
  local top_segs = { "  " .. c.top_left }
  for i = 1, num_cols do
    table.insert(top_segs, string.rep(head_sep, col_widths[i] + 2))
    table.insert(top_segs, (i < num_cols) and c.top_mid or c.top_right)
  end
  local top_str = table.concat(top_segs)
  table.insert(out_lines, top_str)
  table.insert(out_meta, {
    src_lnum = start_idx,
    spans = { { 0, #top_str, hl_border } },
  })

  -- 2. Rows
  for r_i, r in ipairs(rows) do
    local is_header = sep_row_idx and (r_i < sep_row_idx)
    if r.is_sep then
      local mid_segs = { "  " .. c.mid_left }
      for i = 1, num_cols do
        table.insert(mid_segs, string.rep(head_sep, col_widths[i] + 2))
        table.insert(mid_segs, (i < num_cols) and c.mid_mid or c.mid_right)
      end
      local mid_str = table.concat(mid_segs)
      table.insert(out_lines, mid_str)
      table.insert(out_meta, {
        src_lnum = r.src_lnum,
        spans = { { 0, #mid_str, hl_border } },
      })
    else
      local row_parts = { "  " }
      local row_len = 2
      local row_spans = {}

      local function add_part(s, hl)
        local s_col = row_len
        table.insert(row_parts, s)
        row_len = row_len + #s
        if hl then
          table.insert(row_spans, { s_col, row_len, hl })
        end
      end

      add_part(vertical, hl_border)
      for i = 1, num_cols do
        local cell = r.cells[i] or { text = "", width = 0, spans = {} }
        local pad = math.max(0, col_widths[i] - cell.width)
        local align = aligns[i]
        local pad_l, pad_r = 0, pad
        if align == "right" then
          pad_l, pad_r = pad, 0
        elseif align == "center" then
          pad_l = math.floor(pad / 2)
          pad_r = pad - pad_l
        end

        add_part(" " .. string.rep(" ", pad_l), nil)
        local cell_start = row_len
        add_part(cell.text, is_header and hl_header or nil)
        for _, sp in ipairs(cell.spans) do
          table.insert(row_spans, { cell_start + sp[1], cell_start + sp[2], sp[3] })
        end
        add_part(string.rep(" ", pad_r) .. " ", nil)
        add_part(vertical, hl_border)
      end

      table.insert(out_lines, table.concat(row_parts))
      table.insert(out_meta, {
        src_lnum = r.src_lnum,
        spans = row_spans,
      })
    end
  end

  -- 3. Bottom border
  local bot_segs = { "  " .. c.bot_left }
  for i = 1, num_cols do
    table.insert(bot_segs, string.rep(head_sep, col_widths[i] + 2))
    table.insert(bot_segs, (i < num_cols) and c.bot_mid or c.bot_right)
  end
  local bot_str = table.concat(bot_segs)
  table.insert(out_lines, bot_str)
  table.insert(out_meta, {
    src_lnum = end_idx,
    spans = { { 0, #bot_str, hl_border } },
  })

  return out_lines, out_meta
end

--- Compiles the entire source Markdown buffer into a clean, fully rendered read-only document
function M.compile_document(bufnr, win_width)
  local src_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local r_opts = (config.options and config.options.render) or {}
  win_width = win_width or 72

  local sec_by_lnum = {}
  local ok_an, analysis = pcall(analyzer.analyze, bufnr)
  if ok_an and analysis and analysis.sections then
    for _, sec in ipairs(analysis.sections) do
      sec_by_lnum[sec.lnum] = sec
    end
  end

  local out_lines = {}
  local out_meta = {}
  local s2p = {}
  local p2s = {}
  local mermaid_block_idx = 0

  local function push_line(text, src_lnum, meta)
    meta = meta or {}
    table.insert(out_lines, text)
    local p_idx = #out_lines
    meta.src_lnum = src_lnum
    out_meta[p_idx] = meta
    p2s[p_idx] = src_lnum
    if src_lnum and not s2p[src_lnum] then
      s2p[src_lnum] = p_idx
    end
  end

  local i = 1
  local n = #src_lines
  local prev_callout = nil

  while i <= n do
    local line = src_lines[i]

    -- 1. Fenced Code Block (Mermaid or standard code block)
    local indent, lang = line:match("^(%s*)```+([%w_%-%+]*)(.*)$")
    local fence_char = "`"
    if not indent then
      indent, lang = line:match("^(%s*)~~~+([%w_%-%+]*)(.*)$")
      fence_char = "~"
    end

    if indent then
      local lang_clean = vim.trim(lang):lower()
      local block_start = i
      local code_lines = {}
      i = i + 1
      local close_pat = (fence_char == "~") and "^%s*~~~+%s*$" or "^%s*```+%s*$"
      while i <= n and not src_lines[i]:match(close_pat) do
        table.insert(code_lines, src_lines[i])
        i = i + 1
      end
      local block_end = math.min(i, n)

      if lang_clean == "mermaid" or lang_clean == "mmd" then
        -- Render Mermaid diagram directly in the preview buffer (hiding raw code!)
        -- Include active renderer, zoom, and window width in cache key so resizing/zooming re-renders to fit
        mermaid_block_idx = mermaid_block_idx + 1
        local code = table.concat(code_lines, "\n")
        local inner_max_w = math.max(28, win_width - 8)
        local zoomed_max_w = math.max(28, math.floor(inner_max_w * mermaid_zoom + 0.5))
        local mermaid_init = require("super-markdown.mermaid")
        local active_renderer = mermaid_init.get_active_renderer and mermaid_init.get_active_renderer() or "internal"
        local hash = vim.fn.sha256(active_renderer .. ":" .. code .. ":" .. tostring(zoomed_max_w))
        local diagram_lines = nil
        local mmdc_placement = nil
        local mmdc_png_path = nil

        if active_renderer == "mmdc" then
          local mmdc_mod = require("super-markdown.mermaid.mmdc")
          local gfx_mod = require("super-markdown.mermaid.graphics")
          local mmdc_opts = { bufnr = bufnr, diagram_index = mermaid_block_idx }
          local cached_png = mmdc_mod.get_cached_png(code, mmdc_opts)
          if cached_png then
            mmdc_png_path = cached_png
            local base_cols = (config.options.mermaid.mmdc and config.options.mermaid.mmdc.max_cols) or inner_max_w
            local base_rows = (config.options.mermaid.mmdc and config.options.mermaid.mmdc.max_rows) or 20
            local max_cols = math.max(16, math.min(inner_max_w, math.floor(base_cols * mermaid_zoom + 0.5)))
            local max_rows = math.max(6, math.floor(base_rows * mermaid_zoom + 0.5))
            local dims = gfx_mod.calc_image_cells(cached_png, max_cols, max_rows)
            diagram_lines = {}
            for _ = 1, dims.rows do
              table.insert(diagram_lines, "")
            end
            mmdc_placement = {
              png_path = cached_png,
              cols = dims.cols,
              rows = dims.rows,
            }
          else
            local prev_err = mmdc_mod.get_error and mmdc_mod.get_error(code, mmdc_opts) or nil
            if prev_err then
              diagram_lines = { "󰀦 " .. prev_err }
            else
              diagram_lines = { "Rendering Mermaid PNG to .mmdc/ via mmdc..." }
              mmdc_mod.compile(code, mmdc_opts, function(err, res)
                if not err and res and res.png and M.is_open() then
                  M.refresh(true)
                elseif err and M.is_open() then
                  M.refresh(true)
                end
              end)
            end
          end
        else
          diagram_lines = mermaid_cache[hash]
          if not diagram_lines then
            if active_renderer == "termaid" then
              local termaid = require("super-markdown.mermaid.termaid")
              local t_opts = vim.tbl_deep_extend("force", config.options.mermaid.termaid or {}, { max_width = zoomed_max_w })
              local ok, t_res = termaid.render(code, t_opts)
              if ok and t_res and t_res.text_lines and #t_res.text_lines > 0 then
                diagram_lines = t_res.text_lines
              end
            end
            if not diagram_lines then
              diagram_lines = ascii.render(code, { max_width = zoomed_max_w, bare = true })
            end
            mermaid_cache[hash] = diagram_lines
          end
        end

        local diag_w = 38
        for _, dl in ipairs(diagram_lines) do
          local w = vim.fn.strdisplaywidth(dl)
          if w > diag_w then
            diag_w = w
          end
        end
        local box_inner_w = math.max(diag_w + 2, math.min(inner_max_w, math.max(44, win_width - 8)))
        local zoom_tag = (mermaid_zoom ~= 1.0) and string.format(" · %d%%", math.floor(mermaid_zoom * 100 + 0.5)) or ""
        local file_tag = mmdc_png_path and (" · " .. vim.fn.fnamemodify(mmdc_png_path, ":.")) or ""
        local title_badge = string.format("󰡷 Mermaid (%s%s%s)", active_renderer, file_tag, zoom_tag)
        local title_w = vim.fn.strdisplaywidth(title_badge)
        local top_dashes = string.rep("─", math.max(2, box_inner_w - title_w - 3))
        local header_str = "  ╭─ " .. title_badge .. " " .. top_dashes .. "╮"
        push_line(header_str, block_start, {
          spans = {
            { 0, #header_str, "SuperMarkdownCodeBorder" },
            { 7, 7 + #title_badge, "SuperMarkdownMermaidReady" },
          },
          mmdc_placement = mmdc_placement,
          mermaid_code = code,
          mermaid_index = mermaid_block_idx,
          mermaid_png = mmdc_png_path,
        })
        local p_block_start = #out_lines

        for d_idx, d_line in ipairs(diagram_lines) do
          local ratio = (#diagram_lines > 1) and ((d_idx - 1) / (#diagram_lines - 1)) or 0
          local mapped_src = block_start + math.floor(ratio * math.max(0, block_end - block_start) + 0.5)
          mapped_src = math.min(block_end, math.max(block_start, mapped_src))
          local dl_w = vim.fn.strdisplaywidth(d_line)
          local r_pad = string.rep(" ", math.max(1, box_inner_w - dl_w - 1))
          local padded_d = "  │ " .. d_line .. r_pad .. "│"
          local d_spans = highlight_mermaid_diagram_line(padded_d)
          table.insert(d_spans, { #padded_d - 3, #padded_d, "SuperMarkdownCodeBorder" })
          push_line(padded_d, mapped_src, {
            line_hl = "SuperMarkdownCodeBlock",
            spans = d_spans,
            mermaid_code = code,
            mermaid_index = mermaid_block_idx,
            mermaid_png = mmdc_png_path,
          })
        end

        local footer_str = "  ╰" .. string.rep("─", box_inner_w) .. "╯"
        push_line(footer_str, block_end, {
          spans = { { 0, #footer_str, "SuperMarkdownCodeBorder" } },
        })
        local p_block_end = #out_lines

        -- Uniform block-stepping across [block_start .. block_end] -> [p_block_start .. p_block_end]
        for s_l = block_start, block_end do
          local ratio = (block_end > block_start) and ((s_l - block_start) / (block_end - block_start)) or 0
          s2p[s_l] = p_block_start + math.floor(ratio * (p_block_end - p_block_start) + 0.5)
        end
      else
        -- Render styled Code Block without raw ``` fences, with full syntax highlighting
        local cb_opts = r_opts.codeblocks or {}
        local badge = (cb_opts.language_icons and cb_opts.language_icons[lang_clean])
          or (lang_clean ~= "" and ("󰅩 " .. lang_clean) or "󰅩 code")
        local badge_w = vim.fn.strdisplaywidth(badge)
        local box_w = math.max(48, win_width - 8)
        local top_fill = string.rep("─", math.max(4, box_w - badge_w - 5))
        local top_line = "  ╭─ " .. badge .. " " .. top_fill .. "╮"
        push_line(top_line, block_start, {
          spans = {
            { 0, #top_line, "SuperMarkdownCodeBorder" },
            { 7, 7 + #badge, "SuperMarkdownCodeLang" },
          },
        })

        local code_hl_map = highlight_code_block(code_lines, lang_clean)
        local code_prefix = "  │ "
        local prefix_bytes = #code_prefix
        for c_idx, c_line in ipairs(code_lines) do
          local src_l = block_start + c_idx
          local disp = code_prefix .. c_line
          local line_spans = { { 0, prefix_bytes, "SuperMarkdownCodeBorder" } }
          for _, sp in ipairs(code_hl_map[c_idx] or {}) do
            table.insert(line_spans, { prefix_bytes + sp[1], prefix_bytes + sp[2], sp[3] })
          end
          push_line(disp, src_l, {
            line_hl = "SuperMarkdownCodeBlock",
            spans = line_spans,
          })
        end

        local bot_line = "  ╰" .. string.rep("─", math.max(6, box_w)) .. "╯"
        push_line(bot_line, block_end, {
          spans = { { 0, #bot_line, "SuperMarkdownCodeBorder" } },
        })
      end

      prev_callout = nil
      i = i + 1

    -- 2. Contiguous Markdown Table Block
    elseif tables.is_table_row(line) then
      local tbl_start = i
      local tbl_end = i
      while tbl_end + 1 <= n and tables.is_table_row(src_lines[tbl_end + 1]) do
        tbl_end = tbl_end + 1
      end

      local t_lines, t_meta = compile_table_block(src_lines, tbl_start, tbl_end, r_opts.tables)
      local p_tbl_start = #out_lines + 1
      for t_i, tl in ipairs(t_lines) do
        local m = t_meta[t_i] or {}
        local s_l = m.src_lnum or tbl_start
        push_line(tl, s_l, m)
      end
      local p_tbl_end = #out_lines
      for s_l = tbl_start, tbl_end do
        local ratio = (tbl_end > tbl_start) and ((s_l - tbl_start) / (tbl_end - tbl_start)) or 0
        s2p[s_l] = p_tbl_start + math.floor(ratio * (p_tbl_end - p_tbl_start) + 0.5)
      end

      prev_callout = nil
      i = tbl_end + 1

    -- 3. Headings (# H1 .. ###### H6)
    elseif line:match("^(#+)%s+(.*)$") then
      local hashes, title = line:match("^(#+)%s+(.*)$")
      local level = math.min(6, #hashes)
      local h_opts = r_opts.headings or {}
      local icon = (h_opts.icons and h_opts.icons[level]) or "󰲡 "
      local fg_hl = (h_opts.foregrounds and h_opts.foregrounds[level]) or ("SuperMarkdownH" .. level)
      local bg_hl = (h_opts.backgrounds and h_opts.backgrounds[level]) or ("SuperMarkdownH" .. level .. "Bg")

      local clean_title, inline_spans = M.format_inline(title)
      local prefix = " " .. string.rep("  ", math.max(0, level - 1)) .. icon
      local full_line = prefix .. clean_title
      local spans = {
        { 0, #full_line, fg_hl },
      }
      for _, sp in ipairs(inline_spans) do
        table.insert(spans, { #prefix + sp[1], #prefix + sp[2], sp[3] })
      end

      -- Append Spec task rollup badges if present
      local sec = sec_by_lnum[i]
      if sec and sec.counts and sec.counts.total_tasks and sec.counts.total_tasks > 0 then
        local done = sec.counts.checked or 0
        local badge = string.format("  [󰄵 %d/%d]", done, sec.counts.total_tasks)
        local b_start = #full_line
        full_line = full_line .. badge
        local b_hl = (done == sec.counts.total_tasks) and "SuperMarkdownCheckboxChecked" or "SuperMarkdownCheckboxProgress"
        table.insert(spans, { b_start, #full_line, b_hl })
      end

      push_line(full_line, i, {
        line_hl = level <= 2 and bg_hl or nil,
        spans = spans,
        is_heading = true,
        level = level,
      })
      prev_callout = nil
      i = i + 1

    -- 4. Horizontal Divider (---, ***, ___)
    elseif line:match("^%s*%-%s*%-%s*%-[%s%-]*$")
      or line:match("^%s*%*%s*%*%s*%*[%s%*]*$")
      or line:match("^%s*_%s*_%s*_[%s_]*$") then
      local d_char = (r_opts.dividers and r_opts.dividers.char) or "─"
      local d_str = " " .. string.rep(d_char, math.max(30, win_width - 6))
      push_line(d_str, i, {
        spans = { { 0, #d_str, "SuperMarkdownDivider" } },
      })
      prev_callout = nil
      i = i + 1

    -- 5. Callouts & Blockquotes (> [!NOTE] or > quote)
    elseif line:match("^%s*>") then
      local _, c_type, c_title = line:match("^(%s*>%s*)%[!([%w_%-]+)%]%s*(.*)$")
      local c_opts = r_opts.callouts or {}
      local border_char = c_opts.border_char or "▍"

      if c_type then
        local upper = c_type:upper()
        local c_info = (c_opts.types and c_opts.types[upper]) or {
          icon = "󰋽 ",
          title = upper:sub(1, 1) .. upper:sub(2):lower(),
          hl = "SuperMarkdownCalloutNote",
        }
        local disp_title = (c_title and #c_title > 0) and M.format_inline(c_title) or c_info.title
        local out_str = "  " .. border_char .. " " .. c_info.icon .. disp_title
        push_line(out_str, i, {
          spans = { { 0, #out_str, c_info.hl } },
        })
        prev_callout = c_info
      else
        local q_body = line:gsub("^%s*>%s?", "")
        local clean_body, sp = M.format_inline(q_body)
        local hl = (prev_callout and prev_callout.hl) or "SuperMarkdownCalloutNote"
        local prefix = "  " .. border_char .. " "
        local out_str = prefix .. clean_body
        local spans = { { 0, #prefix, hl } }
        for _, s in ipairs(sp) do
          table.insert(spans, { #prefix + s[1], #prefix + s[2], s[3] })
        end
        push_line(out_str, i, { spans = spans })
      end
      i = i + 1

    -- 6. Task Checkboxes (- [ ] / - [x] / - [/] / - [!] / - [?])
    elseif line:match("^%s*[%-%*%+]%s+%[[ xX%-%/%!%?]%]%s") or line:match("^%s*[%-%*%+]%s+%[[ xX%-%/%!%?]%]$") then
      local l_indent, mark, rest = line:match("^(%s*)[%-%*%+]%s+%[([ xX%-%/%!%?])%](.*)$")
      local cb_icons = (r_opts.checkboxes and r_opts.checkboxes.icons) or {}
      local m = mark:lower()
      local info = cb_icons.unchecked or { icon = "󰄱 ", hl = "SuperMarkdownCheckboxUnchecked" }
      if m == "x" then
        info = cb_icons.checked or { icon = "󰄵 ", hl = "SuperMarkdownCheckboxChecked" }
      elseif m == "-" then
        info = cb_icons.canceled or { icon = "󰡖 ", hl = "SuperMarkdownCheckboxCanceled" }
      elseif m == "/" then
        info = cb_icons.progress or { icon = "󰄰 ", hl = "SuperMarkdownCheckboxProgress" }
      elseif m == "!" then
        info = cb_icons.important or { icon = "󰀦 ", hl = "SuperMarkdownCheckboxImportant" }
      elseif m == "?" then
        info = cb_icons.question or { icon = "󰋽 ", hl = "SuperMarkdownCheckboxQuestion" }
      end

      local clean_rest, sp = M.format_inline(rest)
      local prefix = "  " .. l_indent .. info.icon
      local out_str = prefix .. clean_rest
      local spans = { { 0, #prefix, info.hl } }
      if m == "-" then
        table.insert(spans, { #prefix, #out_str, "SuperMarkdownCheckboxCanceled" })
      end
      for _, s in ipairs(sp) do
        table.insert(spans, { #prefix + s[1], #prefix + s[2], s[3] })
      end
      push_line(out_str, i, { spans = spans })
      prev_callout = nil
      i = i + 1

    -- 7. Bullet Lists (- / * / +)
    elseif line:match("^(%s*)[%-%*%+]%s+(.*)$") then
      local l_indent, rest = line:match("^(%s*)[%-%*%+]%s+(.*)$")
      local depth = math.floor(#l_indent / 2)
      local bullets = { "• ", "◦ ", "▪ ", "▫ " }
      local bullet = bullets[(depth % #bullets) + 1]
      local clean_rest, sp = M.format_inline(rest)
      local prefix = "  " .. l_indent .. bullet
      local out_str = prefix .. clean_rest
      local spans = { { 0, #prefix, "SuperMarkdownH2" } }
      for _, s in ipairs(sp) do
        table.insert(spans, { #prefix + s[1], #prefix + s[2], s[3] })
      end
      push_line(out_str, i, { spans = spans })
      prev_callout = nil
      i = i + 1

    -- 8. Ordered Lists (1. / 2.)
    elseif line:match("^(%s*%d+%.)%s+(.*)$") then
      local num_prefix, rest = line:match("^(%s*%d+%.)%s+(.*)$")
      local clean_rest, sp = M.format_inline(rest)
      local prefix = "  " .. num_prefix .. " "
      local out_str = prefix .. clean_rest
      local spans = { { 0, #prefix, "SuperMarkdownH3" } }
      for _, s in ipairs(sp) do
        table.insert(spans, { #prefix + s[1], #prefix + s[2], s[3] })
      end
      push_line(out_str, i, { spans = spans })
      prev_callout = nil
      i = i + 1

    -- 9. Regular Paragraph / Blank Line
    else
      if vim.trim(line) == "" then
        push_line("", i, {})
      else
        local clean_line, sp = M.format_inline(line)
        local prefix = "  "
        local out_str = prefix .. clean_line
        local spans = {}
        for _, s in ipairs(sp) do
          table.insert(spans, { #prefix + s[1], #prefix + s[2], s[3] })
        end
        push_line(out_str, i, { spans = spans })
      end
      prev_callout = nil
      i = i + 1
    end
  end

  return out_lines, out_meta, s2p, p2s
end

local last_refresh_key = nil

function M.refresh(force)
  if not (M.is_open() and preview_buf and vim.api.nvim_buf_is_valid(preview_buf)) then
    return
  end
  if not (source_buf and vim.api.nvim_buf_is_valid(source_buf)) then
    return
  end

  local win_w = vim.api.nvim_win_get_width(preview_win)
  local mermaid_init = require("super-markdown.mermaid")
  local active_renderer = mermaid_init.get_active_renderer and mermaid_init.get_active_renderer() or "internal"
  local src_tick = vim.api.nvim_buf_get_changedtick(source_buf)
  local refresh_key = string.format("%d:%d:%d:%d:%s:%.2f", preview_buf, source_buf, src_tick, win_w, tostring(active_renderer), mermaid_zoom)
  if not force and last_refresh_key == refresh_key then
    local gfx_mod = require("super-markdown.mermaid.graphics")
    if active_renderer == "mmdc" then
      gfx_mod.sync_window(preview_win)
    elseif gfx_mod.has_active and gfx_mod.has_active() then
      gfx_mod.clear_all()
    end
    return
  end
  last_refresh_key = refresh_key

  local saved_p_view = nil
  if preview_win and vim.api.nvim_win_is_valid(preview_win) then
    pcall(function()
      saved_p_view = vim.api.nvim_win_call(preview_win, vim.fn.winsaveview)
    end)
  end

  local out_lines, out_meta, s2p, p2s = M.compile_document(source_buf, win_w)
  source_to_preview = s2p
  preview_to_source = p2s
  current_out_meta = out_meta

  vim.bo[preview_buf].modifiable = true
  vim.bo[preview_buf].readonly = false
  vim.api.nvim_buf_set_lines(preview_buf, 0, -1, false, out_lines)
  vim.bo[preview_buf].modifiable = false
  vim.bo[preview_buf].readonly = true
  vim.bo[preview_buf].modified = false

  if saved_p_view and preview_win and vim.api.nvim_win_is_valid(preview_win) then
    local total_p = math.max(1, #out_lines)
    saved_p_view.lnum = math.max(1, math.min(total_p, saved_p_view.lnum or 1))
    saved_p_view.topline = math.max(1, math.min(total_p, saved_p_view.topline or 1))
    pcall(vim.api.nvim_win_call, preview_win, function()
      vim.fn.winrestview(saved_p_view)
    end)
  end

  vim.api.nvim_buf_clear_namespace(preview_buf, NS_ID, 0, -1)
  local gfx_mod = require("super-markdown.mermaid.graphics")
  if active_renderer ~= "mmdc" then
    if gfx_mod.has_active and gfx_mod.has_active() then
      gfx_mod.clear_all()
    end
  else
    gfx_mod.clear_window(preview_win)
    gfx_mod.clear_buffer(preview_buf)
  end
  local has_mmdc_placements = false

  for p_idx, meta in ipairs(out_meta) do
    local lnum = p_idx - 1
    if meta.line_hl then
      pcall(vim.api.nvim_buf_set_extmark, preview_buf, NS_ID, lnum, 0, {
        line_hl_group = meta.line_hl,
        priority = 80,
      })
    end
    if meta.spans then
      for s_idx, sp in ipairs(meta.spans) do
        pcall(vim.api.nvim_buf_set_extmark, preview_buf, NS_ID, lnum, sp[1], {
          end_col = sp[2],
          hl_group = sp[3],
          priority = 90 + math.min(100, s_idx),
        })
      end
    end
    if meta.mmdc_placement then
      gfx_mod.register_placement(preview_buf, {
        png_path = meta.mmdc_placement.png_path,
        anchor_lnum = p_idx,
        row_offset = 1,
        col_offset = 4,
        cols = meta.mmdc_placement.cols,
        rows = meta.mmdc_placement.rows,
      })
      has_mmdc_placements = true
    end
  end

  if has_mmdc_placements and preview_win and vim.api.nvim_win_is_valid(preview_win) then
    local target_win = preview_win
    vim.schedule(function()
      if vim.api.nvim_win_is_valid(target_win) then
        gfx_mod.sync_window(target_win)
      end
    end)
  end

  -- Mirror active diff highlights, signs & ghost lines into the compiled preview buffer
  M.refresh_diff(source_buf)

  local cur_win = vim.api.nvim_get_current_win()
  local s_win = nil
  if source_win and vim.api.nvim_win_is_valid(source_win) and vim.api.nvim_win_get_buf(source_win) == source_buf then
    s_win = source_win
  end
  if s_win and cur_win == s_win then
    M.sync_from_source()
  elseif cur_win == preview_win then
    M.sync_from_preview()
  end

  pcall(function()
    local sticky = require("super-markdown.sticky")
    if sticky.is_enabled() then
      sticky.update_all()
    end
  end)
end

--- Refresh diff overlay mirrored into the Live Preview Pane (for Reader Mode / Side Preview review)
--- @param bufnr? number
function M.refresh_diff(bufnr)
  if not (M.is_open() and preview_buf and vim.api.nvim_buf_is_valid(preview_buf)) then
    return
  end
  local sbuf = bufnr or source_buf
  if not (sbuf and sbuf == source_buf and vim.api.nvim_buf_is_valid(sbuf)) then
    return
  end
  pcall(function()
    local spec_diff = require("super-markdown.spec.diff")
    if spec_diff.render_into_buf then
      spec_diff.render_into_buf(sbuf, preview_buf, source_to_preview)
    end
  end)
end

function M.debounced_refresh()
  if not M.is_open() then return end
  if debounce_timer then
    debounce_timer:stop()
  else
    debounce_timer = vim.uv.new_timer()
  end
  debounce_timer:start(
    50,
    0,
    vim.schedule_wrap(function()
      if M.is_open() then
        M.refresh()
      end
    end)
  )
end

local function resolve_source_win()
  local tab = vim.api.nvim_get_current_tabpage()
  if source_win and vim.api.nvim_win_is_valid(source_win) and vim.api.nvim_win_get_tabpage(source_win) == tab then
    if not source_buf or vim.api.nvim_win_get_buf(source_win) == source_buf then
      return source_win
    end
  end
  if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if w ~= preview_win and vim.api.nvim_win_get_buf(w) == source_buf then
        source_win = w
        return w
      end
    end
  end
  if source_win and vim.api.nvim_win_is_valid(source_win) and vim.api.nvim_win_get_tabpage(source_win) == tab then
    return source_win
  end
  return nil
end

local function attach_source_buf_autocmds()
  local tab = vim.api.nvim_get_current_tabpage()
  local tp = tab_previews[tab]
  if tp and tp.buffer_augroup_id then
    pcall(vim.api.nvim_del_augroup_by_id, tp.buffer_augroup_id)
    tp.buffer_augroup_id = nil
  end
  if buffer_augroup_id then
    pcall(vim.api.nvim_del_augroup_by_id, buffer_augroup_id)
    buffer_augroup_id = nil
  end
  if not (source_buf and vim.api.nvim_buf_is_valid(source_buf)) then
    return
  end
  buffer_augroup_id = vim.api.nvim_create_augroup("SuperMarkdownPreviewPaneBufTab_" .. tab .. "_" .. source_buf, { clear = true })
  if tp then
    tp.buffer_augroup_id = buffer_augroup_id
  end
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufWritePost", "BufReadPost", "FileChangedShellPost" }, {
    group = buffer_augroup_id,
    buffer = source_buf,
    callback = function(ev)
      if ev.event == "TextChanged" or ev.event == "TextChangedI" then
        local ok_r, r_mod = pcall(require, "super-markdown.render")
        if ok_r and r_mod.is_auto_render_enabled and not r_mod.is_auto_render_enabled() then
          return
        end
      end
      M.debounced_refresh()
    end,
  })
  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
    group = buffer_augroup_id,
    buffer = source_buf,
    callback = function()
      if vim.api.nvim_get_current_win() ~= preview_win then
        M.sync_from_source(true)
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "BufWipeout", "BufDelete" }, {
    group = buffer_augroup_id,
    buffer = source_buf,
    callback = function()
      local found_buf = nil
      local found_win = nil
      local ok_t, toc = pcall(require, "super-markdown.toc")
      for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if w ~= preview_win and vim.api.nvim_win_is_valid(w) then
          local b = vim.api.nvim_win_get_buf(w)
          local tb = ok_t and toc.resolve_markdown_buf(b) or b
          if tb ~= source_buf and ok_t and toc.is_markdown_buf(tb) then
            found_buf = tb
            found_win = w
            break
          end
        end
      end
      if found_buf then
        M.switch_source(found_buf, found_win)
      else
        M.close()
      end
    end,
  })
end

function M.switch_source(new_buf, new_win)
  if not M.is_open() then
    return
  end
  if not new_buf or not vim.api.nvim_buf_is_valid(new_buf) then
    return
  end
  local ok_t, toc = pcall(require, "super-markdown.toc")
  local target_buf = ok_t and toc.resolve_markdown_buf(new_buf) or new_buf
  if ok_t and not toc.is_markdown_buf(target_buf) then
    return
  end
  if target_buf == source_buf and (not new_win or new_win == source_win) then
    return
  end

  source_buf = target_buf
  if new_win and vim.api.nvim_win_is_valid(new_win) and new_win ~= preview_win then
    source_win = new_win
  else
    source_win = resolve_source_win()
  end

  local tab = vim.api.nvim_get_current_tabpage()
  if tab_previews[tab] then
    tab_previews[tab].source_buf = source_buf
    tab_previews[tab].source_win = source_win
  end

  attach_source_buf_autocmds()
  M.refresh()
  if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
    pcall(function()
      require("super-markdown.mermaid.graphics").clear_buffer(source_buf)
      require("super-markdown.render").render(source_buf)
    end)
  end
  pcall(function()
    require("super-markdown.preview_pane").sync_from_source()
  end)
end

local function map_source_to_preview(src_lnum)
  if not (preview_buf and vim.api.nvim_buf_is_valid(preview_buf)) then
    return 1
  end
  local total_p = math.max(1, vim.api.nvim_buf_line_count(preview_buf))
  local target = source_to_preview[src_lnum]
  if not target then
    for l = src_lnum, 1, -1 do
      if source_to_preview[l] then
        target = source_to_preview[l]
        break
      end
    end
  end
  if not target and source_buf and vim.api.nvim_buf_is_valid(source_buf) then
    local total_s = vim.api.nvim_buf_line_count(source_buf)
    for l = src_lnum + 1, total_s do
      if source_to_preview[l] then
        target = source_to_preview[l]
        break
      end
    end
  end
  return math.max(1, math.min(total_p, target or 1))
end

local function map_preview_to_source(p_lnum)
  if not (source_buf and vim.api.nvim_buf_is_valid(source_buf)) then
    return 1
  end
  local total_s = math.max(1, vim.api.nvim_buf_line_count(source_buf))
  local target = preview_to_source[p_lnum]
  if not target then
    for l = p_lnum, 1, -1 do
      if preview_to_source[l] then
        target = preview_to_source[l]
        break
      end
    end
  end
  if not target and preview_buf and vim.api.nvim_buf_is_valid(preview_buf) then
    local total_p = vim.api.nvim_buf_line_count(preview_buf)
    for l = p_lnum + 1, total_p do
      if preview_to_source[l] then
        target = preview_to_source[l]
        break
      end
    end
  end
  return math.max(1, math.min(total_s, target or 1))
end

local function get_sync_flags()
  local p_opts = (config.options and config.options.preview_pane) or {}
  local enabled = (p_opts.sync_scroll ~= false)
  local from_src = enabled and (p_opts.sync_from_source ~= false)
  local from_prv = enabled and (p_opts.sync_from_preview ~= false)
  return from_src, from_prv
end

local function get_sync_label()
  local from_src, from_prv = get_sync_flags()
  if from_src and from_prv then
    return "Sync: Both"
  elseif from_src then
    return "Sync: Source→Preview"
  elseif from_prv then
    return "Sync: Preview→Source"
  else
    return "Sync: Off"
  end
end

function M.get_source_win()
  return resolve_source_win()
end

function M.is_editor_visible()
  return resolve_source_win() ~= nil
end

function M.map_source_to_preview(src_lnum)
  return map_source_to_preview(src_lnum)
end

function M.map_preview_to_source(p_lnum)
  return map_preview_to_source(p_lnum)
end

function M.get_meta(p_lnum)
  return current_out_meta and current_out_meta[p_lnum] or nil
end

function M.is_heading_line(p_lnum)
  local m = M.get_meta(p_lnum)
  return (m and m.is_heading == true) or false
end

function M.get_active_source_line()
  if M.is_open() and (not M.is_editor_visible() or vim.api.nvim_get_current_win() == preview_win) then
    local p_cur = vim.api.nvim_win_get_cursor(preview_win)[1]
    return map_preview_to_source(p_cur)
  end
  local s_win = resolve_source_win()
  if s_win then
    return vim.api.nvim_win_get_cursor(s_win)[1]
  end
  return 1
end

function M.is_auto_refresh_enabled()
  local p_opts = (config.options and config.options.preview_pane) or {}
  return p_opts.auto_refresh ~= false
end

function M.get_auto_refresh_interval()
  local p_opts = (config.options and config.options.preview_pane) or {}
  local ms = tonumber(p_opts.auto_refresh_interval) or 1000
  return math.max(200, math.floor(ms))
end

local function get_auto_refresh_label()
  if M.is_auto_refresh_enabled() then
    local ms = M.get_auto_refresh_interval()
    if ms % 1000 == 0 then
      return string.format("Auto:%ds(a)", ms / 1000)
    else
      return string.format("Auto:%dms(a)", ms)
    end
  end
  return "Auto:Off(a)"
end

local function is_lines_equal(a, b)
  if #a ~= #b then
    return false
  end
  for i = 1, #a do
    if a[i] ~= b[i] then
      return false
    end
  end
  return true
end

local function update_winbar()
  if not M.is_open() then
    return
  end
  local src_name = (source_buf and vim.api.nvim_buf_is_valid(source_buf))
      and vim.fn.fnamemodify(vim.api.nvim_buf_get_name(source_buf), ":t")
    or "Markdown"
  if src_name == "" then
    src_name = "Markdown"
  end
  local editor_visible = M.is_editor_visible()
  local mode_badge = editor_visible and get_sync_label() or "Reader Mode (Editor Hidden)"
  local auto_badge = get_auto_refresh_label()
  local edit_hint = editor_visible and "e: Hide Editor | <CR>/2-Click: Focus Edit" or "e/<CR>/2-Click: Show Editor"
  pcall(
    vim.api.nvim_set_option_value,
    "winbar",
    string.format(
      " 󰍔 SuperMarkdown Preview — %s [%s | %s | t: TOC | T: Picker | %s | ?: Help | q: Close] ",
      src_name,
      mode_badge,
      auto_badge,
      edit_hint
    ),
    { win = preview_win }
  )
end

--- Check tracked markdown buffers for external/AI disk edits and refresh visual mode, preview pane, and TOC sidebar
function M.check_and_refresh_buffers(force)
  if not M.is_open() and not force then
    local ok_sb, sb = pcall(require, "super-markdown.toc.sidebar")
    if not (ok_sb and sb.is_open()) then
      M.stop_auto_refresh()
      return
    end
  end

  local target_bufs = {}
  local seen = {}
  local function add_buf(b)
    if b and vim.api.nvim_buf_is_valid(b) and not seen[b] then
      seen[b] = true
      table.insert(target_bufs, b)
    end
  end

  add_buf(source_buf)
  pcall(function()
    local sb = require("super-markdown.toc.sidebar")
    add_buf(sb.get_source_buf())
  end)
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(w) then
      local b = vim.api.nvim_win_get_buf(w)
      if vim.api.nvim_buf_is_valid(b) then
        local ft = vim.bo[b].filetype
        if ft == "markdown" or ft == "md" or ft == "markdown.mdx" then
          add_buf(b)
        end
      end
    end
  end

  local mode = vim.api.nvim_get_mode().mode
  local in_insert = mode:match("^[iR]") ~= nil

  for _, buf in ipairs(target_bufs) do
    local filepath = vim.api.nvim_buf_get_name(buf)
    local state = file_watch_state[buf]
    if not state then
      state = { mtime_key = nil, tick = vim.api.nvim_buf_get_changedtick(buf) }
      file_watch_state[buf] = state
    end

    local disk_changed = false
    if filepath and filepath ~= "" and vim.bo[buf].buftype == "" then
      local stat = vim.uv.fs_stat(filepath)
      if stat and stat.mtime then
        local mtime_key = tostring(stat.mtime.sec) .. ":" .. tostring(stat.mtime.nsec or 0) .. ":" .. tostring(stat.size or 0)
        local is_first_check = (state.mtime_key == nil)
        if is_first_check then
          state.mtime_key = mtime_key
        elseif state.mtime_key ~= mtime_key then
          state.mtime_key = mtime_key
          disk_changed = true
        end

        if (disk_changed or force) and not vim.bo[buf].modified and not in_insert then
          pcall(function()
            vim.bo[buf].autoread = true
          end)
          if disk_changed or force then
            pcall(vim.cmd, "silent! checktime " .. buf)
          end

          -- Direct disk comparison & reload for hidden buffers (Reader Mode) or sub-second AI writes
          local ok_r, disk_lines = pcall(vim.fn.readfile, filepath)
          if ok_r and type(disk_lines) == "table" then
            local cur_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
            if not is_lines_equal(cur_lines, disk_lines) then
              local win_views = {}
              for _, w in ipairs(vim.api.nvim_list_wins()) do
                if vim.api.nvim_win_is_valid(w) and vim.api.nvim_win_get_buf(w) == buf then
                  pcall(function()
                    win_views[w] = vim.api.nvim_win_call(w, vim.fn.winsaveview)
                  end)
                end
              end
              pcall(vim.api.nvim_buf_set_lines, buf, 0, -1, false, disk_lines)
              pcall(function()
                vim.bo[buf].modified = false
              end)
              -- REQ-11: Compact live AI-change digest when disk auto-refresh detects external edits
              pcall(function()
                local spec_diff = require("super-markdown.spec.diff")
                spec_diff.invalidate_cache(buf)
                spec_diff.summarize_reload_delta(buf, cur_lines, disk_lines)
                if spec_diff.is_enabled(buf) then
                  spec_diff.render(buf)
                end
              end)
              local new_total = math.max(1, #disk_lines)
              for w, v in pairs(win_views) do
                if vim.api.nvim_win_is_valid(w) then
                  v.lnum = math.max(1, math.min(new_total, v.lnum or 1))
                  v.topline = math.max(1, math.min(new_total, v.topline or 1))
                  pcall(vim.api.nvim_win_call, w, function()
                    vim.fn.winrestview(v)
                  end)
                end
              end
              disk_changed = true
            end
          end
        end
      end
    end

    local new_tick = vim.api.nvim_buf_get_changedtick(buf)
    local buf_changed = (new_tick ~= state.tick)
    state.tick = new_tick

    if disk_changed or buf_changed or force then
      -- 1. Update in-buffer visual mode & folds
      pcall(function()
        local r = require("super-markdown.render")
        if r.is_enabled(buf) then
          r.render(buf, force)
        end
      end)
      pcall(function()
        local f = require("super-markdown.folds")
        if f.refresh then
          f.refresh(buf)
        end
      end)
      -- 2. Update Live Preview Pane if watching this buffer
      if M.is_open() and source_buf == buf then
        M.refresh(force)
      end
      -- 3. Update TOC Sidebar if watching this buffer
      pcall(function()
        local sb = require("super-markdown.toc.sidebar")
        if sb.is_open() and sb.get_source_buf() == buf then
          sb.refresh()
        end
      end)
    end
  end
end

function M.stop_auto_refresh()
  if auto_refresh_timer then
    pcall(function()
      auto_refresh_timer:stop()
      auto_refresh_timer:close()
    end)
    auto_refresh_timer = nil
  end
end

function M.start_auto_refresh(force)
  M.stop_auto_refresh()
  if not M.is_auto_refresh_enabled() then
    return
  end
  if not force and not M.is_open() then
    return
  end
  local interval = M.get_auto_refresh_interval()
  auto_refresh_timer = vim.uv.new_timer()
  auto_refresh_timer:start(
    interval,
    interval,
    vim.schedule_wrap(function()
      if not M.is_auto_refresh_enabled() then
        M.stop_auto_refresh()
        return
      end
      M.check_and_refresh_buffers(false)
    end)
  )
end

--- Toggle or configure interval auto-refresh: nil/"toggle", "on"/"off", or interval in ms (e.g. 500, 1000)
function M.set_auto_refresh(arg)
  config.options.preview_pane = config.options.preview_pane or {}
  local p_opts = config.options.preview_pane

  if arg == nil or arg == "" or arg == "toggle" then
    p_opts.auto_refresh = not M.is_auto_refresh_enabled()
  elseif type(arg) == "boolean" then
    p_opts.auto_refresh = arg
  elseif tonumber(arg) then
    p_opts.auto_refresh_interval = math.max(200, math.floor(tonumber(arg)))
    p_opts.auto_refresh = true
  elseif type(arg) == "string" then
    local s = arg:lower()
    if s == "on" or s == "true" or s == "enable" or s == "1" then
      p_opts.auto_refresh = true
    elseif s == "off" or s == "false" or s == "disable" or s == "0" then
      p_opts.auto_refresh = false
    else
      vim.notify(
        "SuperMarkdown: Invalid auto_refresh option '" .. tostring(arg) .. "' (use: on, off, toggle, or interval ms like 1000)",
        vim.log.levels.WARN
      )
      return
    end
  end

  if p_opts.auto_refresh then
    M.start_auto_refresh()
    M.check_and_refresh_buffers(true)
    vim.notify(
      string.format("SuperMarkdown: Auto-Refresh Enabled (%dms) — Visual, Preview & Sidebar 󰑐", M.get_auto_refresh_interval()),
      vim.log.levels.INFO
    )
  else
    M.stop_auto_refresh()
    vim.notify("SuperMarkdown: Auto-Refresh Disabled 󰄱", vim.log.levels.INFO)
  end

  update_winbar()
  pcall(function()
    local sb = require("super-markdown.toc.sidebar")
    if sb.is_open() then
      sb.refresh()
    end
  end)
end

M.toggle_auto_refresh = M.set_auto_refresh

--- Set or cycle scroll synchronization mode: "both", "source", "preview", "off", or nil to cycle
function M.set_sync(mode)
  config.options.preview_pane = config.options.preview_pane or {}
  local p_opts = config.options.preview_pane

  if not mode or mode == "" or mode == "toggle" or mode == "cycle" then
    local from_src, from_prv = get_sync_flags()
    if from_src and from_prv then
      mode = "source"
    elseif from_src then
      mode = "preview"
    elseif from_prv then
      mode = "off"
    else
      mode = "both"
    end
  end

  mode = mode:lower()
  if mode == "both" or mode == "on" or mode == "all" then
    p_opts.sync_scroll = true
    p_opts.sync_from_source = true
    p_opts.sync_from_preview = true
  elseif mode == "source" or mode == "editor" or mode == "from_source" then
    p_opts.sync_scroll = true
    p_opts.sync_from_source = true
    p_opts.sync_from_preview = false
  elseif mode == "preview" or mode == "from_preview" then
    p_opts.sync_scroll = true
    p_opts.sync_from_source = false
    p_opts.sync_from_preview = true
  elseif mode == "off" or mode == "none" or mode == "false" or mode == "disable" then
    p_opts.sync_scroll = false
    p_opts.sync_from_source = false
    p_opts.sync_from_preview = false
  else
    vim.notify(
      "SuperMarkdown: Invalid preview_sync mode '" .. mode .. "' (use: both, source, preview, off)",
      vim.log.levels.WARN
    )
    return
  end

  update_winbar()
  vim.notify("SuperMarkdown Preview " .. get_sync_label() .. " 󰑐", vim.log.levels.INFO)
end

local last_src_cursor = nil
local last_src_top = nil
local last_src_win = nil
local last_prv_cursor = nil
local last_prv_top = nil
local last_prv_win = nil

--- Sync preview pane cursor & viewport from editable source window
function M.sync_from_source(skip_unchanged)
  local from_src, _ = get_sync_flags()
  if not from_src or is_syncing or not M.is_open() then
    return
  end
  if vim.api.nvim_get_current_win() == preview_win then
    return
  end
  local s_win = resolve_source_win()
  if not s_win then
    return
  end

  local src_cursor = vim.api.nvim_win_get_cursor(s_win)[1]
  local src_top = vim.fn.line("w0", s_win)
  if skip_unchanged and src_cursor == last_src_cursor and src_top == last_src_top and preview_win == last_src_win then
    return true
  end
  last_src_cursor = src_cursor
  last_src_top = src_top
  last_src_win = preview_win

  is_syncing = true
  local ok, _ = pcall(function()
    local target_p_line = map_source_to_preview(src_cursor)
    local total_p = math.max(1, vim.api.nvim_buf_line_count(preview_buf))
    local p_lnum = math.max(1, math.min(total_p, target_p_line))

    -- Maintain exact relative window line offset in 1-to-1 sections and step proportionally across blocks
    local offset = math.max(0, src_cursor - src_top)
    local p_top = math.max(1, math.min(p_lnum, p_lnum - offset))

    vim.api.nvim_win_call(preview_win, function()
      vim.fn.winrestview({ lnum = p_lnum, topline = p_top, col = 0 })
    end)
    vim.api.nvim_win_set_cursor(preview_win, { p_lnum, 0 })
  end)
  is_syncing = false
  return ok
end

--- Sync editable source window cursor & viewport from preview pane
function M.sync_from_preview(skip_unchanged)
  local _, from_prv = get_sync_flags()
  if not from_prv or is_syncing or not M.is_open() then
    return
  end
  if vim.api.nvim_get_current_win() ~= preview_win then
    return
  end
  local s_win = resolve_source_win()
  if not s_win then
    return
  end

  local p_cursor = vim.api.nvim_win_get_cursor(preview_win)[1]
  local p_top = vim.fn.line("w0", preview_win)
  if skip_unchanged and p_cursor == last_prv_cursor and p_top == last_prv_top and s_win == last_prv_win then
    return true
  end
  last_prv_cursor = p_cursor
  last_prv_top = p_top
  last_prv_win = s_win

  is_syncing = true
  local ok, _ = pcall(function()
    local target_s_line = map_preview_to_source(p_cursor)
    local total_s = math.max(1, vim.api.nvim_buf_line_count(source_buf))
    local s_lnum = math.max(1, math.min(total_s, target_s_line))

    local offset = math.max(0, p_cursor - p_top)
    local s_top = math.max(1, math.min(s_lnum, s_lnum - offset))

    vim.api.nvim_win_call(s_win, function()
      vim.fn.winrestview({ lnum = s_lnum, topline = s_top, col = 0 })
    end)
    vim.api.nvim_win_set_cursor(s_win, { s_lnum, 0 })
  end)
  is_syncing = false
  return ok
end

function M.sync_scroll()
  if not M.is_open() then
    return
  end
  if vim.api.nvim_get_current_win() == preview_win then
    M.sync_from_preview()
  else
    M.sync_from_source()
  end
end

--- Jump to a heading's 1-indexed source line in both Preview Pane and Editor (even if Editor is hidden)
function M.jump_to_heading_line(src_lnum, focus_target, to_top, keep_folded)
  if to_top == nil then
    to_top = (config.options and config.options.toc and config.options.toc.sidebar and config.options.toc.sidebar.scroll_to_top) ~= false
  end
  local view_cmd
  if keep_folded then
    view_cmd = to_top and "normal! zt" or "normal! zz"
  else
    view_cmd = to_top and "normal! zvzt" or "normal! zvzz"
  end

  local s_win = resolve_source_win()
  local p_open = M.is_open()
  is_syncing = true

  if s_win and source_buf and vim.api.nvim_buf_is_valid(source_buf) then
    local total_s = math.max(1, vim.api.nvim_buf_line_count(source_buf))
    local clamped_s = math.max(1, math.min(total_s, src_lnum or 1))
    pcall(vim.api.nvim_win_set_cursor, s_win, { clamped_s, 0 })
    pcall(vim.api.nvim_win_call, s_win, function()
      vim.cmd(view_cmd)
    end)
  end

  if p_open and preview_buf and vim.api.nvim_buf_is_valid(preview_buf) then
    local target_p = map_source_to_preview(src_lnum or 1)
    local total_p = math.max(1, vim.api.nvim_buf_line_count(preview_buf))
    local clamped_p = math.max(1, math.min(total_p, target_p))
    pcall(vim.api.nvim_win_set_cursor, preview_win, { clamped_p, 0 })
    pcall(vim.api.nvim_win_call, preview_win, function()
      vim.cmd(view_cmd)
    end)
  end

  is_syncing = false

  if focus_target then
    if p_open and not s_win then
      pcall(vim.api.nvim_set_current_win, preview_win)
    elseif s_win then
      pcall(vim.api.nvim_set_current_win, s_win)
    end
  end
end

--- Hide the editable Markdown window so only the Live Preview (and optional TOC Sidebar) is visible
function M.hide_editor()
  if not M.is_open() then
    M.open({ focus_preview = true })
  end
  if not M.is_open() then
    return
  end
  if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
    vim.bo[source_buf].bufhidden = "hide"
    vim.bo[source_buf].buflisted = true
  end
  local s_win = resolve_source_win()
  if s_win and s_win ~= preview_win and #vim.api.nvim_tabpage_list_wins(0) > 1 then
    pcall(vim.api.nvim_set_current_win, preview_win)
    pcall(vim.api.nvim_win_close, s_win, false)
    source_win = nil
  end
  update_winbar()
  pcall(function()
    local sb = require("super-markdown.toc.sidebar")
    if sb.is_open() then
      sb.sync_cursor()
    end
  end)
end

--- Show the editable Markdown window alongside the Live Preview at the given source line and topline
function M.show_editor(target_src_lnum, target_src_top, focus_editor)
  if not (source_buf and vim.api.nvim_buf_is_valid(source_buf)) then
    return nil
  end
  local s_win = resolve_source_win()
  if not s_win and M.is_open() then
    local p_opts = (config.options and config.options.preview_pane) or {}
    local pos = p_opts.position or "right"
    local p_width = vim.api.nvim_win_get_width(preview_win)
    local split_w = math.max(40, math.floor(p_width * 0.5))
    local split_cmd = (pos == "left")
      and ("rightbelow vertical " .. split_w .. " split")
      or ("leftabove vertical " .. split_w .. " split")

    vim.api.nvim_win_call(preview_win, function()
      vim.cmd(split_cmd)
      s_win = vim.api.nvim_get_current_win()
      vim.api.nvim_win_set_buf(s_win, source_buf)
      pcall(vim.api.nvim_set_option_value, "number", true, { win = s_win })
      pcall(vim.api.nvim_set_option_value, "cursorline", true, { win = s_win })
      pcall(vim.api.nvim_set_option_value, "signcolumn", "yes", { win = s_win })
      pcall(vim.api.nvim_set_option_value, "winbar", "", { win = s_win })
    end)
    source_win = s_win
    pcall(function()
      require("super-markdown.render").attach(source_buf)
      require("super-markdown.folds").attach(source_buf)
    end)
  end

  if s_win and vim.api.nvim_win_is_valid(s_win) then
    local total_s = math.max(1, vim.api.nvim_buf_line_count(source_buf))
    local src_lnum = math.max(1, math.min(total_s, target_src_lnum or 1))
    is_syncing = true
    if focus_editor ~= false then
      pcall(vim.api.nvim_set_current_win, s_win)
    end
    pcall(vim.api.nvim_win_set_cursor, s_win, { src_lnum, 0 })
    pcall(vim.api.nvim_win_call, s_win, function()
      vim.cmd("normal! zv")
      if target_src_top then
        vim.fn.winrestview({ lnum = src_lnum, topline = math.max(1, math.min(src_lnum, target_src_top)), col = 0 })
      else
        vim.cmd("normal! zz")
      end
    end)
    is_syncing = false
    update_winbar()
    M.sync_from_source()
  end
  return s_win
end

--- Toggle visibility of the editable Markdown split while keeping Live Preview open
function M.toggle_editor()
  if not M.is_open() then
    M.open({ focus_preview = true })
    M.hide_editor()
    return
  end
  if M.is_editor_visible() then
    M.hide_editor()
  else
    local p_cursor = vim.api.nvim_win_get_cursor(preview_win)[1]
    local p_top = vim.fn.line("w0", preview_win)
    local src_lnum = map_preview_to_source(p_cursor)
    local offset = math.max(0, p_cursor - p_top)
    local src_top = math.max(1, math.min(src_lnum, src_lnum - offset))
    M.show_editor(src_lnum, src_top, true)
  end
end

--- Enter Reader Mode: open Live Preview, hide Editor split, and open TOC Sidebar (on 'left' or 'right')
function M.reader_mode(pos)
  if not M.is_open() then
    M.open({ focus_preview = true })
  end
  M.hide_editor()
  local sb = require("super-markdown.toc.sidebar")
  local target_pos = (pos == "left" or pos == "right") and pos or nil
  if not sb.is_open() then
    sb.open({ position = target_pos, focus_sidebar = false })
  elseif target_pos and sb.get_position() ~= target_pos then
    sb.set_position(target_pos)
  else
    sb.refresh()
  end
  if M.is_open() then
    pcall(vim.api.nvim_set_current_win, preview_win)
  end
end

function M.jump_to_source()
  if not M.is_open() then
    return
  end

  local p_cursor = vim.api.nvim_win_get_cursor(preview_win)[1]
  local p_top = vim.fn.line("w0", preview_win)
  local src_lnum = map_preview_to_source(p_cursor)
  local offset = math.max(0, p_cursor - p_top)
  local src_top = math.max(1, math.min(src_lnum, src_lnum - offset))

  local s_win = resolve_source_win()
  if not s_win then
    -- Editor split was hidden: make Edit Mode visible at the exact same line and screen offset!
    M.show_editor(src_lnum, src_top, true)
    return
  end

  is_syncing = true
  vim.api.nvim_set_current_win(s_win)
  pcall(vim.api.nvim_win_set_cursor, s_win, { src_lnum, 0 })
  pcall(vim.api.nvim_win_call, s_win, function()
    vim.cmd("normal! zv")
    vim.fn.winrestview({ lnum = src_lnum, topline = src_top, col = 0 })
  end)
  is_syncing = false

  M.sync_from_source()
end

function M.close()
  if debounce_timer then
    debounce_timer:stop()
    debounce_timer:close()
    debounce_timer = nil
  end
  local tab = vim.api.nvim_get_current_tabpage()
  local tp = tab_previews[tab]
  if tp then
    if tp.global_augroup_id then
      pcall(vim.api.nvim_del_augroup_by_id, tp.global_augroup_id)
    end
    if tp.buffer_augroup_id then
      pcall(vim.api.nvim_del_augroup_by_id, tp.buffer_augroup_id)
    end
    tab_previews[tab] = nil
  else
    if global_augroup_id then
      pcall(vim.api.nvim_del_augroup_by_id, global_augroup_id)
      global_augroup_id = nil
    end
    if buffer_augroup_id then
      pcall(vim.api.nvim_del_augroup_by_id, buffer_augroup_id)
      buffer_augroup_id = nil
    end
    if augroup_id then
      pcall(vim.api.nvim_del_augroup_by_id, augroup_id)
      augroup_id = nil
    end
  end

  local win_to_close = (tp and tp.preview_win) or preview_win
  local buf_to_delete = (tp and tp.preview_buf) or preview_buf
  local ok_gfx, gfx_mod = pcall(require, "super-markdown.mermaid.graphics")
  if ok_gfx then
    if win_to_close then
      gfx_mod.clear_window(win_to_close)
    end
    if buf_to_delete then
      gfx_mod.clear_buffer(buf_to_delete)
    end
  end
  local prev_win = resolve_source_win()
  local prev_buf = (tp and tp.source_buf) or source_buf
  local restore_lnum = 1
  if preview_win and vim.api.nvim_win_is_valid(preview_win) then
    local p_cur = vim.api.nvim_win_get_cursor(preview_win)[1]
    restore_lnum = map_preview_to_source(p_cur)
  end

  preview_win = nil
  preview_buf = nil
  source_buf = nil
  source_win = nil
  source_to_preview = {}
  preview_to_source = {}
  current_out_meta = {}
  is_syncing = false
  last_synced_s_top = nil
  last_synced_s_cursor = nil
  last_synced_p_top = nil
  last_synced_p_cursor = nil

  if prev_win and vim.api.nvim_win_is_valid(prev_win) and prev_win ~= win_to_close then
    pcall(vim.api.nvim_set_current_win, prev_win)
    if win_to_close and vim.api.nvim_win_is_valid(win_to_close) then
      pcall(vim.api.nvim_win_close, win_to_close, true)
    end
  elseif win_to_close and vim.api.nvim_win_is_valid(win_to_close) and prev_buf and vim.api.nvim_buf_is_valid(prev_buf) then
    -- Editor split was hidden: restore the editable Markdown buffer into this window at the current line
    pcall(vim.api.nvim_win_set_buf, win_to_close, prev_buf)
    pcall(vim.api.nvim_set_option_value, "number", true, { win = win_to_close })
    pcall(vim.api.nvim_set_option_value, "cursorline", true, { win = win_to_close })
    pcall(vim.api.nvim_set_option_value, "signcolumn", "yes", { win = win_to_close })
    pcall(vim.api.nvim_set_option_value, "winbar", "", { win = win_to_close })
    pcall(vim.api.nvim_win_set_cursor, win_to_close, { restore_lnum, 0 })
    pcall(vim.api.nvim_set_current_win, win_to_close)
  elseif win_to_close and vim.api.nvim_win_is_valid(win_to_close) then
    pcall(vim.api.nvim_win_close, win_to_close, true)
  end

  if buf_to_delete and vim.api.nvim_buf_is_valid(buf_to_delete) then
    pcall(vim.api.nvim_buf_delete, buf_to_delete, { force = true })
  end
  if prev_buf and vim.api.nvim_buf_is_valid(prev_buf) then
    pcall(function()
      require("super-markdown.render").render(prev_buf)
    end)
  end
end

function M.open(opts)
  opts = opts or {}
  local cur_win = vim.api.nvim_get_current_win()
  local cur_buf = opts.bufnr or vim.api.nvim_win_get_buf(cur_win)
  local ok_t, toc = pcall(require, "super-markdown.toc")
  local resolved = ok_t and toc.resolve_markdown_buf(cur_buf) or cur_buf

  if M.is_open() then
    if resolved and resolved ~= source_buf and ok_t and toc.is_markdown_buf(resolved) then
      M.switch_source(resolved, cur_win)
    else
      M.refresh()
    end
    return
  end

  source_buf = resolved
  source_win = cur_win

  local p_opts = (config.options and config.options.preview_pane) or {}
  local pos = opts.position or p_opts.position or "right"
  local width_cfg = opts.width or p_opts.width or 0.5
  local total_cols = vim.o.columns
  local width = (width_cfg <= 1) and math.floor(total_cols * width_cfg) or math.floor(width_cfg)
  width = math.max(40, width)

  local split_cmd = (pos == "left")
    and ("topleft vertical " .. width .. " split")
    or ("botright vertical " .. width .. " split")
  vim.cmd(split_cmd)

  preview_win = vim.api.nvim_get_current_win()
  preview_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(preview_win, preview_buf)

  -- Configure read-only preview window appearance
  pcall(vim.api.nvim_set_option_value, "number", false, { win = preview_win })
  pcall(vim.api.nvim_set_option_value, "relativenumber", false, { win = preview_win })
  pcall(vim.api.nvim_set_option_value, "signcolumn", "no", { win = preview_win })
  pcall(vim.api.nvim_set_option_value, "statuscolumn", "", { win = preview_win })
  pcall(vim.api.nvim_set_option_value, "wrap", p_opts.wrap == true, { win = preview_win })
  pcall(vim.api.nvim_set_option_value, "linebreak", true, { win = preview_win })
  pcall(vim.api.nvim_set_option_value, "cursorline", true, { win = preview_win })
  pcall(vim.api.nvim_set_option_value, "conceallevel", 2, { win = preview_win })
  pcall(vim.api.nvim_set_option_value, "concealcursor", "nvic", { win = preview_win })
  pcall(vim.api.nvim_set_option_value, "winfixbuf", true, { win = preview_win })
  update_winbar()

  -- Attach folding to read-only preview window
  local folds_mod = require("super-markdown.folds")
  folds_mod.attach_preview_win(preview_win, preview_buf)

  vim.bo[preview_buf].buftype = "nofile"
  vim.bo[preview_buf].bufhidden = "wipe"
  vim.bo[preview_buf].swapfile = false
  vim.bo[preview_buf].filetype = "supermarkdown_preview"

  local tab = vim.api.nvim_get_current_tabpage()
  tab_previews[tab] = {
    preview_win = preview_win,
    preview_buf = preview_buf,
    source_buf = source_buf,
    source_win = source_win,
  }

  -- Keymaps inside the read-only preview pane
  local function bind_preview_keys()
    if not (preview_buf and vim.api.nvim_buf_is_valid(preview_buf)) then
      return
    end
    local function bmap(mode, lhs, rhs, desc)
      vim.keymap.set(mode, lhs, rhs, {
        buffer = preview_buf,
        nowait = true,
        silent = true,
        noremap = true,
        desc = desc,
      })
    end
    bmap("n", "q", M.close, "Close Live Preview Pane")
    bmap("n", "Q", M.close, "Close Live Preview Pane")
    bmap("n", "<Esc>", M.close, "Close Live Preview Pane")
    bmap("n", "r", function()
      M.check_and_refresh_buffers(true)
    end, "Refresh Live Preview Pane & Check Disk Changes")
    bmap("n", "a", function()
      M.set_auto_refresh("toggle")
    end, "Toggle Interval Auto-Refresh (Disk / Visual / Preview / Sidebar)")
    bmap("n", "m", "<Nop>", "Disable accidental mark creation in Preview Pane")
    local km = (config.options and config.options.keymaps) or {}
    local prefix_lhs = {}
    do
      local all_lhs = {}
      for _, v in pairs(km) do
        if type(v) == "string" and v ~= "" then
          table.insert(all_lhs, v)
        end
      end
      for _, a in ipairs(all_lhs) do
        for _, b in ipairs(all_lhs) do
          if #b > #a and b:sub(1, #a) == a then
            prefix_lhs[a] = true
            break
          end
        end
      end
    end
    local function kmap(mode, lhs, rhs, desc)
      if lhs and lhs ~= "" then
        local opts = { buffer = preview_buf, silent = true, noremap = true, desc = "SuperMarkdown: " .. desc }
        if not prefix_lhs[lhs] then
          opts.nowait = true
        end
        vim.keymap.set(mode, lhs, rhs, opts)
      end
    end
    local function preview_source_lnum()
      local p_cur = (preview_win and vim.api.nvim_win_is_valid(preview_win)) and vim.api.nvim_win_get_cursor(preview_win)[1] or 1
      return map_preview_to_source(p_cur) or 1
    end
    kmap("n", km.toggle_sticky, function()
      require("super-markdown.sticky").toggle()
    end, "Toggle Sticky Stacked Headers")
    kmap("n", km.diff_toggle, function()
      if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        require("super-markdown.spec.diff").toggle(source_buf)
        M.refresh_diff(source_buf)
      end
    end, "Toggle Git Spec Change Highlights")
    kmap("n", km.diff_dashboard, function()
      if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        require("super-markdown.spec.diff").open_diff_dashboard(source_buf)
      end
    end, "Open Agent Spec Changes & Review HUD")
    kmap("n", km.diff_split, function()
      if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        require("super-markdown.spec.diff").open_diff_split(source_buf)
      end
    end, "Toggle Rendered Side-by-Side Git Diff")
    kmap("n", km.diff_inline, function()
      if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        require("super-markdown.spec.diff").toggle_inline_deleted(source_buf)
        M.refresh_diff(source_buf)
      end
    end, "Toggle Inline Previous/Deleted Ghost Lines")
    kmap("n", km.diff_checkpoint, function()
      if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        require("super-markdown.spec.diff").set_checkpoint(source_buf)
        M.refresh_diff(source_buf)
      end
    end, "Set Review Checkpoint ('Since Last Review')")
    kmap("n", km.diff_base_toggle, function()
      if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        require("super-markdown.spec.diff").toggle_base_mode(source_buf)
        M.refresh_diff(source_buf)
      end
    end, "Cycle Diff Base (git Index ➔ HEAD ➔ Checkpoint)")
    kmap("n", km.diff_base_picker, function()
      if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        require("super-markdown.spec.diff").pick_base_ref(source_buf, function()
          M.refresh_diff(source_buf)
        end)
      end
    end, "Pick Diff Base (Index / HEAD / merge-base / Commit / Checkpoint)")
    kmap("n", km.diff_changed_only, function()
      if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        require("super-markdown.spec.diff").toggle_changed_only(source_buf)
      end
    end, "Toggle Changed-Only View (Fold Unchanged Sections)")
    kmap("n", km.diff_focus_changes, function()
      if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        require("super-markdown.spec.diff").focus_changes(source_buf)
      end
    end, "Focus ONLY Changes vs HEAD or Branch of Choice")
    kmap("n", km.hunk_accept, function()
      if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        require("super-markdown.spec.diff").accept_hunk_at_cursor(source_buf, preview_source_lnum())
        M.refresh_diff(source_buf)
      end
    end, "Accept & Stage Diff Hunk at Cursor")
    kmap("n", km.hunk_unstage, function()
      if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        require("super-markdown.spec.diff").unstage_hunk_at_cursor(source_buf, preview_source_lnum())
        M.refresh_diff(source_buf)
      end
    end, "Unstage Git Hunk at Cursor Back to Unreviewed Queue")
    kmap("n", km.hunk_revert, function()
      if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        require("super-markdown.spec.diff").revert_hunk_at_cursor(source_buf, preview_source_lnum())
        M.refresh(true)
      end
    end, "Revert Diff Hunk at Cursor to Base")
    kmap("n", km.section_accept, function()
      if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        require("super-markdown.spec.diff").accept_section_at_cursor(source_buf, preview_source_lnum())
        M.refresh_diff(source_buf)
      end
    end, "Accept & Stage All Diff Hunks in Current Section")
    kmap("n", km.section_revert, function()
      if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        require("super-markdown.spec.diff").revert_section_at_cursor(source_buf, preview_source_lnum())
        M.refresh(true)
      end
    end, "Revert All Diff Hunks in Current Section")
    kmap("n", km.stale_approval_diff, function()
      if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        require("super-markdown.spec.diff").open_stale_approval_diff(source_buf, preview_source_lnum())
      end
    end, "Inspect Exact Diff Since Section Was Approved")
    if km.auto_refresh and km.auto_refresh ~= "" then
      bmap("n", km.auto_refresh, function()
        M.set_auto_refresh("toggle")
      end, "Toggle Interval Auto-Refresh")
    end
    local toggle_lhs = km.preview_pane
    if toggle_lhs and toggle_lhs ~= "" then
      bmap("n", toggle_lhs, M.toggle, "Toggle Live Preview Pane")
    end
    if km.toggle_mermaid_renderer and km.toggle_mermaid_renderer ~= "" then
      bmap("n", km.toggle_mermaid_renderer, function()
        require("super-markdown.mermaid").toggle_renderer()
      end, "Toggle Mermaid Renderer (Termaid / Internal / MMDC)")
    end
    bmap("n", "t", function()
      require("super-markdown.toc.sidebar").toggle()
    end, "Toggle Table of Contents Sidebar")
    bmap("n", "S", function()
      local sb = require("super-markdown.toc.sidebar")
      if not sb.is_open() then
        sb.open()
      else
        sb.set_position("toggle")
      end
    end, "Flip TOC Sidebar Position (Left ↔ Right)")
    if km.toc_sidebar and km.toc_sidebar ~= "" then
      bmap("n", km.toc_sidebar, function()
        require("super-markdown.toc.sidebar").toggle()
      end, "Toggle Table of Contents Sidebar")
    end
    bmap("n", "T", function()
      require("super-markdown.toc.picker").open()
    end, "Open Table of Contents Picker")
    if km.toc and km.toc ~= "" then
      bmap("n", km.toc, function()
        require("super-markdown.toc.picker").open()
      end, "Open Table of Contents Picker")
    end
    bmap("n", "e", function()
      M.toggle_editor()
    end, "Toggle Edit Mode Split Visibility")
    if km.toggle_editor and km.toggle_editor ~= "" then
      bmap("n", km.toggle_editor, function()
        M.toggle_editor()
      end, "Toggle Edit Mode Split Visibility")
    end
    bmap("n", "E", function()
      M.reader_mode()
    end, "Enter Reader Mode (Hide Editor + Open TOC Sidebar)")
    if km.reader_mode and km.reader_mode ~= "" then
      bmap("n", km.reader_mode, function()
        M.reader_mode()
      end, "Enter Reader Mode (Hide Editor + Open TOC Sidebar)")
    end
    bmap("n", "s", function()
      M.set_sync("cycle")
    end, "Cycle Scroll Sync Mode (Both / Source→Preview / Preview→Source / Off)")

    -- Cross-view fold keybindings adhering to standard Vim folds (Normal & Visual mode)
    bmap("n", "za", function() folds_mod.toggle_header() end, "Toggle Heading Fold across Views")
    bmap("x", "za", function() folds_mod.fold_visual("toggle") end, "Toggle Heading Folds in Selection across Views")
    bmap("n", "zc", function() folds_mod.collapse_header() end, "Collapse Heading Fold across Views")
    bmap("x", "zc", function() folds_mod.fold_visual("collapse") end, "Collapse Heading Folds in Selection across Views")
    bmap("n", "zo", function() folds_mod.expand_header() end, "Expand Heading Fold across Views")
    bmap("x", "zo", function() folds_mod.fold_visual("expand") end, "Expand Heading Folds in Selection across Views")
    bmap("n", "zM", function() folds_mod.collapse_all() end, "Collapse All across Views")
    bmap("n", "zR", function() folds_mod.expand_all() end, "Expand All across Views")
    bmap("n", "zm", function() folds_mod.fold_more() end, "Fold More across Views")
    bmap("n", "zr", function() folds_mod.fold_less() end, "Fold Less across Views")
    bmap("n", "<Space>", function() folds_mod.toggle_header() end, "Toggle Heading Fold across Views")
    bmap("x", "<Space>", function() folds_mod.fold_visual("toggle") end, "Toggle Heading Folds in Selection across Views")
    bmap("n", "-", function() folds_mod.collapse_header() end, "Collapse Heading Fold across Views")
    bmap("x", "-", function() folds_mod.fold_visual("collapse") end, "Collapse Heading Folds in Selection across Views")
    bmap("n", "+", function() folds_mod.expand_header() end, "Expand Heading Fold across Views")
    bmap("x", "+", function() folds_mod.fold_visual("expand") end, "Expand Heading Folds in Selection across Views")

    bmap("n", "<CR>", function()
      local p_cur = vim.api.nvim_win_get_cursor(preview_win)[1]
      local meta = M.get_meta(p_cur)
      if meta and meta.is_heading then
        folds_mod.toggle_header()
      else
        M.jump_to_source()
      end
    end, "Toggle Heading Fold / Jump to Editable Source Buffer at Current Line")
    bmap({ "n", "v", "x", "s" }, "<2-LeftMouse>", function()
      local mode = vim.api.nvim_get_mode().mode
      if mode:match("^[vVsS\22\19]") then
        vim.cmd("normal! \27")
      end
      local mouse = vim.fn.getmousepos()
      if mouse and mouse.winid == preview_win and mouse.line >= 1 then
        pcall(vim.api.nvim_win_set_cursor, preview_win, { mouse.line, math.max(0, (mouse.column or 1) - 1) })
      end
      M.jump_to_source()
    end, "Double-Click to Show / Jump to Editable Source Buffer at Same Line")
    bmap("n", "gx", function()
      local p_line = vim.api.nvim_win_get_cursor(preview_win)[1]
      local s_line = map_preview_to_source(p_line)
      if s_line and source_buf and vim.api.nvim_buf_is_valid(source_buf) then
        local ref = link_tool.get_reference_at(source_buf, s_line, 0)
        if ref then
          local s_win = resolve_source_win() or M.show_editor(s_line, nil, true)
          if s_win then
            vim.api.nvim_set_current_win(s_win)
            pcall(vim.api.nvim_win_set_cursor, s_win, { s_line, 0 })
            link_tool.follow()
          end
        end
      end
    end, "Follow Link in Source Line")
    bmap("n", "=", function() M.zoom_mermaid(0.25) end, "Zoom In Mermaid Diagrams in Viewer")
    bmap("n", "<C-=>", function() M.zoom_mermaid(0.25) end, "Zoom In Mermaid Diagrams in Viewer")
    bmap("n", "_", function() M.zoom_mermaid(-0.25) end, "Zoom Out Mermaid Diagrams in Viewer")
    bmap("n", "<C-->", function() M.zoom_mermaid(-0.25) end, "Zoom Out Mermaid Diagrams in Viewer")
    bmap("n", "z0", function() M.reset_mermaid_zoom() end, "Reset Mermaid Zoom in Viewer")
    bmap("n", "<C-0>", function() M.reset_mermaid_zoom() end, "Reset Mermaid Zoom in Viewer")
    local function open_mermaid_popup()
      local code, idx = find_mermaid_at_preview_cursor()
      if not code then
        vim.notify("SuperMarkdown: No Mermaid diagram found in document", vim.log.levels.WARN)
        return
      end
      require("super-markdown.mermaid.preview").open(code, { bufnr = source_buf, diagram_index = idx })
    end
    bmap("n", "p", open_mermaid_popup, "Open Mermaid Diagram in Floating Zoom/Pan Preview")
    if km.mermaid_preview and km.mermaid_preview ~= "" then
      bmap("n", km.mermaid_preview, open_mermaid_popup, "Open Mermaid Diagram in Floating Zoom/Pan Preview")
    end
    bmap("n", "b", function()
      local code, idx, png = find_mermaid_at_preview_cursor()
      if not code then
        vim.notify("SuperMarkdown: No Mermaid diagram found in document", vim.log.levels.WARN)
        return
      end
      local mmdc_mod = require("super-markdown.mermaid.mmdc")
      local prev_mod = require("super-markdown.mermaid.preview")
      local m_opts = { bufnr = source_buf, diagram_index = idx }
      local target = (png and vim.fn.filereadable(png) == 1) and png or mmdc_mod.get_cached_png(code, m_opts)
      if target then
        prev_mod.open_png_in_buffer(target, { split = "tab" })
      elseif mmdc_mod.is_available() then
        vim.notify("SuperMarkdown: Rendering Mermaid PNG to .mmdc/ ...", vim.log.levels.INFO)
        mmdc_mod.compile(code, m_opts, function(err, res)
          if not err and res and res.png then
            prev_mod.open_png_in_buffer(res.png, { split = "tab" })
          else
            vim.notify("SuperMarkdown: " .. tostring(err or "mmdc PNG conversion failed"), vim.log.levels.WARN)
          end
        end)
      else
        vim.notify("SuperMarkdown: 'mmdc' CLI is not installed — cannot generate PNG.", vim.log.levels.WARN)
      end
    end, "Open Mermaid PNG (.mmdc/) in Dedicated Buffer")
    bmap("n", "?", function()
      require("super-markdown.help").toggle("viewer")
    end, "Show Viewer & Sidebar Shortcut Help")
  end

  bind_preview_keys()

  -- Return focus to editor window if configured (default: keep focus in editor so user can keep typing)
  if opts.focus_preview ~= true and p_opts.focus_on_open ~= true then
    if source_win and vim.api.nvim_win_is_valid(source_win) then
      vim.api.nvim_set_current_win(source_win)
    end
  end

  M.refresh()
  if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
    pcall(function()
      require("super-markdown.mermaid.graphics").clear_buffer(source_buf)
      require("super-markdown.render").render(source_buf)
    end)
  end
  if M.is_auto_refresh_enabled() then
    M.start_auto_refresh()
  end

  -- Attach live-sync autocommands
  global_augroup_id = vim.api.nvim_create_augroup("SuperMarkdownPreviewPaneTab_" .. tab, { clear = true })
  augroup_id = global_augroup_id
  if tab_previews[tab] then
    tab_previews[tab].global_augroup_id = global_augroup_id
  end

  -- Auto-switch preview when focusing another markdown buffer
  vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter", "BufWinEnter" }, {
    group = global_augroup_id,
    callback = function(args)
      if not M.is_open() then return end
      local win = vim.api.nvim_get_current_win()
      local buf = args.buf
      if not buf or not vim.api.nvim_buf_is_valid(buf) or buf == 0 then
        buf = vim.api.nvim_win_get_buf(win)
      end
      if buf == preview_buf then return end
      local ok_s, sb = pcall(require, "super-markdown.toc.sidebar")
      if ok_s and buf == sb.get_buf() then return end

      local p_opts = (config.options and config.options.preview_pane) or {}
      if p_opts.auto_switch_buffer == false then return end

      local ok_tc, tc = pcall(require, "super-markdown.toc")
      local target_buf = ok_tc and tc.resolve_markdown_buf(buf) or buf
      if ok_tc and tc.is_markdown_buf(target_buf) then
        if target_buf ~= source_buf then
          M.switch_source(target_buf, win)
        elseif win ~= source_win and vim.api.nvim_win_is_valid(win) then
          source_win = win
          M.sync_from_source()
        end
      end
    end,
  })

  vim.api.nvim_create_autocmd("FocusGained", {
    group = global_augroup_id,
    callback = function()
      if M.is_auto_refresh_enabled() then
        M.check_and_refresh_buffers(false)
      end
    end,
  })
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = global_augroup_id,
    buffer = preview_buf,
    callback = function()
      if vim.api.nvim_get_current_win() == preview_win then
        M.sync_from_preview(true)
        pcall(function()
          local sb = require("super-markdown.toc.sidebar")
          if sb.is_open() then
            sb.sync_cursor()
          end
        end)
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter" }, {
    group = global_augroup_id,
    buffer = preview_buf,
    callback = function()
      bind_preview_keys()
    end,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = global_augroup_id,
    callback = function()
      if is_syncing or not M.is_open() then
        return
      end
      if vim.api.nvim_get_current_win() == preview_win then
        M.sync_from_preview(true)
      else
        M.sync_from_source(true)
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
    group = global_augroup_id,
    callback = function()
      M.debounced_refresh()
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = global_augroup_id,
    buffer = preview_buf,
    callback = function()
      preview_buf = nil
      M.close()
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = global_augroup_id,
    pattern = tostring(preview_win),
    callback = function()
      M.close()
    end,
  })

  attach_source_buf_autocmds()
end

function M.toggle(opts)
  opts = opts or {}
  local pane_cfg = (config.options and config.options.preview_pane) or {}
  local mode = opts.mode or pane_cfg.mode or "builtin"
  if mode == "browser" or mode == "nvim" or mode == "carbonyl" then
    local web = require("super-markdown.web_preview")
    if web.is_terminal_open() then
      web.stop()
    else
      web.start(nil, { in_nvim = true, open_browser = true })
    end
    return
  elseif mode == "external" then
    local web = require("super-markdown.web_preview")
    if web.is_running() then
      web.stop()
    else
      web.start_external(nil, { open_browser = true })
    end
    return
  end

  if M.is_open() then
    local cur_win = vim.api.nvim_get_current_win()
    local cur_buf = vim.api.nvim_win_get_buf(cur_win)
    if cur_win ~= preview_win and cur_buf ~= preview_buf then
      local ok_t, toc = pcall(require, "super-markdown.toc")
      local resolved = ok_t and toc.resolve_markdown_buf(cur_buf) or cur_buf
      if resolved and resolved ~= source_buf and ok_t and toc.is_markdown_buf(resolved) then
        M.switch_source(resolved, cur_win)
        vim.notify("SuperMarkdown: Live Preview switched to active buffer 󰄵", vim.log.levels.INFO)
        return
      end
    end
    M.close()
    vim.notify("SuperMarkdown: Live Preview Pane Closed 󰄱", vim.log.levels.INFO)
  else
    M.open(opts)
    vim.notify("SuperMarkdown: Live Preview Pane Opened 󰄵", vim.log.levels.INFO)
  end
end

return M
