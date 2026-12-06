local analyzer = require("super-markdown.spec.analyzer")
local checkpoint = require("super-markdown.spec.checkpoint")
local config = require("super-markdown.config")

local M = {}

local NS_DIFF = vim.api.nvim_create_namespace("super_markdown_spec_diff")
local DIFF_AUGROUP = vim.api.nvim_create_augroup("SuperMarkdownSpecDiffLive", { clear = true })

local diff_states = {} -- bufnr -> { enabled = bool, show_inline_deleted = bool, base_ref = string, hunks = {}, stats = {} }
local dash_win = nil
local dash_buf = nil
local split_sessions = {} -- tabpage -> { source_buf, source_win, base_buf, base_win, prev_tab }

local function get_diff_opts()
  local opts = (config.options and config.options.diff) or {}
  return {
    base_ref = opts.base_ref or "HEAD",
    show_inline_deleted = opts.show_inline_deleted ~= false,
    word_diff = opts.word_diff ~= false,
    line_highlights = opts.line_highlights ~= false,
    max_ghost_lines = opts.max_ghost_lines or 12,
  }
end

--- Pure Lua Longest Common Subsequence line diff fallback
--- @param old_lines string[]
--- @param new_lines string[]
--- @return table hunks, table stats
local function lua_line_diff(old_lines, new_lines)
  local hunks = {}
  local stats = { added = 0, modified = 0, deleted = 0 }
  local o_len = #old_lines
  local n_len = #new_lines

  local o_idx = 1
  local n_idx = 1

  while o_idx <= o_len or n_idx <= n_len do
    if o_idx <= o_len and n_idx <= n_len and old_lines[o_idx] == new_lines[n_idx] then
      o_idx = o_idx + 1
      n_idx = n_idx + 1
    else
      local o_start = o_idx
      local n_start = n_idx

      local found_o, found_n = nil, nil
      for lookahead = 1, 50 do
        for di = 0, lookahead do
          local oi = o_start + di
          local ni = n_start + (lookahead - di)
          if oi <= o_len and ni <= n_len and old_lines[oi] == new_lines[ni] then
            found_o = oi
            found_n = ni
            break
          end
        end
        if found_o then break end
      end

      local o_end = found_o and (found_o - 1) or o_len
      local n_end = found_n and (found_n - 1) or n_len

      local del_count = math.max(0, o_end - o_start + 1)
      local add_count = math.max(0, n_end - n_start + 1)

      local h_type = "change"
      if del_count == 0 and add_count > 0 then
        h_type = "add"
        stats.added = stats.added + add_count
      elseif add_count == 0 and del_count > 0 then
        h_type = "delete"
        stats.deleted = stats.deleted + del_count
      else
        stats.modified = stats.modified + math.max(add_count, del_count)
      end

      local old_hunk_lines = {}
      for i = o_start, o_end do
        table.insert(old_hunk_lines, old_lines[i])
      end
      local new_hunk_lines = {}
      for i = n_start, n_end do
        table.insert(new_hunk_lines, new_lines[i])
      end

      local at_eof = (h_type == "delete") and (n_start > n_len)
      table.insert(hunks, {
        type = h_type,
        start_line = at_eof and math.max(1, n_len) or math.max(1, n_start),
        end_line = at_eof and math.max(1, n_len) or math.max(n_start, n_end),
        at_eof = at_eof,
        old_start = o_start,
        old_count = del_count,
        new_count = add_count,
        old_lines = old_hunk_lines,
        new_lines = new_hunk_lines,
      })

      o_idx = o_end + 1
      n_idx = n_end + 1
    end
  end

  return hunks, stats
end

--- Fast C-level diff using Neovim's built-in vim.diff (histogram algorithm)
--- @param old_lines string[]
--- @param new_lines string[]
--- @return table hunks, table stats
function M.diff_lines(old_lines, new_lines)
  if type(vim.diff) ~= "function" then
    return lua_line_diff(old_lines, new_lines)
  end

  local old_str = #old_lines > 0 and (table.concat(old_lines, "\n") .. "\n") or ""
  local new_str = #new_lines > 0 and (table.concat(new_lines, "\n") .. "\n") or ""

  local ok, indices = pcall(vim.diff, old_str, new_str, {
    result_type = "indices",
    algorithm = "histogram",
  })
  if not ok or type(indices) ~= "table" then
    return lua_line_diff(old_lines, new_lines)
  end

  local hunks = {}
  local stats = { added = 0, modified = 0, deleted = 0 }
  local n_len = #new_lines

  for _, idx in ipairs(indices) do
    local start_a, count_a, start_b, count_b = idx[1], idx[2], idx[3], idx[4]
    local old_hunk_lines = {}
    for i = start_a, start_a + count_a - 1 do
      if old_lines[i] ~= nil then
        table.insert(old_hunk_lines, old_lines[i])
      end
    end
    local new_hunk_lines = {}
    for i = start_b, start_b + count_b - 1 do
      if new_lines[i] ~= nil then
        table.insert(new_hunk_lines, new_lines[i])
      end
    end

    local h_type = "change"
    local h_start = start_b
    local h_end = start_b + math.max(1, count_b) - 1
    local at_eof = false

    if count_a == 0 and count_b > 0 then
      h_type = "add"
      stats.added = stats.added + count_b
    elseif count_b == 0 and count_a > 0 then
      h_type = "delete"
      stats.deleted = stats.deleted + count_a
      -- Pure deletion happens right after line `start_b` in new_lines
      if start_b >= n_len then
        at_eof = n_len > 0
        h_start = math.max(1, n_len)
        h_end = h_start
      else
        h_start = math.max(1, start_b + 1)
        h_end = h_start
      end
    else
      stats.modified = stats.modified + math.max(count_a, count_b)
    end

    table.insert(hunks, {
      type = h_type,
      start_line = math.max(1, h_start),
      end_line = math.max(1, h_end),
      at_eof = at_eof,
      old_start = start_a,
      old_count = count_a,
      new_count = count_b,
      old_lines = old_hunk_lines,
      new_lines = new_hunk_lines,
    })
  end

  return hunks, stats
end

--- Tokenize a line into words, punctuation, and whitespace with 0-based byte spans
--- @param line string
--- @return table[] tokens ({ text, start_col, end_col })
local function tokenize_words(line)
  local tokens = {}
  local pos = 1
  local len = #line
  while pos <= len do
    local s, e = line:find("^%s+", pos)
    if not s then
      s, e = line:find("^[%w_]+", pos)
    end
    if not s then
      s, e = pos, pos
    end
    table.insert(tokens, {
      text = line:sub(s, e),
      start_col = s - 1,
      end_col = e,
    })
    pos = e + 1
  end
  return tokens
end

--- Compute word-level diff spans between an old line and a new line.
--- Returns { old_spans = { {start_col, end_col}, ... }, new_spans = { {start_col, end_col}, ... } }
--- @param old_line string
--- @param new_line string
--- @return table
function M.compute_word_diff(old_line, new_line)
  local old_spans = {}
  local new_spans = {}
  if not old_line or not new_line or old_line == new_line then
    return { old_spans = old_spans, new_spans = new_spans }
  end

  local old_toks = tokenize_words(old_line)
  local new_toks = tokenize_words(new_line)

  -- Skip word-diff on extraordinarily long minified lines to stay snappy
  if #old_toks > 400 or #new_toks > 400 then
    return {
      old_spans = #old_line > 0 and { { 0, #old_line } } or {},
      new_spans = #new_line > 0 and { { 0, #new_line } } or {},
    }
  end

  local function merge_span(list, s_col, e_col)
    if s_col >= e_col then return end
    local last = list[#list]
    if last and last[2] == s_col then
      last[2] = e_col
    else
      table.insert(list, { s_col, e_col })
    end
  end

  if type(vim.diff) == "function" then
    local old_texts, new_texts = {}, {}
    for i, t in ipairs(old_toks) do old_texts[i] = t.text end
    for i, t in ipairs(new_toks) do new_texts[i] = t.text end

    local a_str = #old_texts > 0 and (table.concat(old_texts, "\n") .. "\n") or ""
    local b_str = #new_texts > 0 and (table.concat(new_texts, "\n") .. "\n") or ""
    local ok, indices = pcall(vim.diff, a_str, b_str, { result_type = "indices" })
    if ok and type(indices) == "table" then
      for _, idx in ipairs(indices) do
        local sa, ca, sb, cb = idx[1], idx[2], idx[3], idx[4]
        if ca > 0 then
          local first_t = old_toks[sa]
          local last_t = old_toks[sa + ca - 1]
          if first_t and last_t then
            merge_span(old_spans, first_t.start_col, last_t.end_col)
          end
        end
        if cb > 0 then
          local first_t = new_toks[sb]
          local last_t = new_toks[sb + cb - 1]
          if first_t and last_t then
            merge_span(new_spans, first_t.start_col, last_t.end_col)
          end
        end
      end
      return { old_spans = old_spans, new_spans = new_spans }
    end
  end

  -- Fallback: common prefix / suffix trim
  local prefix = 0
  while prefix < #old_toks and prefix < #new_toks and old_toks[prefix + 1].text == new_toks[prefix + 1].text do
    prefix = prefix + 1
  end
  local suffix = 0
  while (prefix + suffix) < #old_toks and (prefix + suffix) < #new_toks
    and old_toks[#old_toks - suffix].text == new_toks[#new_toks - suffix].text do
    suffix = suffix + 1
  end
  if prefix + 1 <= #old_toks - suffix then
    merge_span(old_spans, old_toks[prefix + 1].start_col, old_toks[#old_toks - suffix].end_col)
  end
  if prefix + 1 <= #new_toks - suffix then
    merge_span(new_spans, new_toks[prefix + 1].start_col, new_toks[#new_toks - suffix].end_col)
  end
  return { old_spans = old_spans, new_spans = new_spans }
end

--- Build virtual-line chunks for an old/deleted line with optional word-diff strikethrough highlights
--- @param prefix string
--- @param text string
--- @param word_spans table[]|nil
--- @return table[] virt_line_chunks
local function build_ghost_line_chunks(prefix, text, word_spans)
  local chunks = {
    { prefix, "SuperMarkdownDiffSignDelete" },
  }
  if not word_spans or #word_spans == 0 or text == "" then
    table.insert(chunks, { text, "SuperMarkdownDiffDeleteLine" })
    return chunks
  end

  local cursor = 0
  local len = #text
  for _, span in ipairs(word_spans) do
    local s, e = span[1], span[2]
    if s > cursor then
      table.insert(chunks, { text:sub(cursor + 1, s), "SuperMarkdownDiffDeleteLine" })
    end
    if e > s then
      table.insert(chunks, { text:sub(s + 1, e), "SuperMarkdownDiffDeleteWord" })
    end
    cursor = math.max(cursor, e)
  end
  if cursor < len then
    table.insert(chunks, { text:sub(cursor + 1), "SuperMarkdownDiffDeleteLine" })
  end
  return chunks
end

local git_file_cache = {} -- file_path -> { is_git = bool, dir = string, rel_path = string }
local git_head_cache = {} -- key (file_path:base_ref) -> { old_lines = table|nil, ts = number }
local diff_compute_cache = {} -- bufnr -> { tick = number, base_ref = string, ts = number, hunks = table, stats = table, sec_diffs = table, old_lines = table|nil }
local GIT_HEAD_TTL_NS = 5 * 1e9 -- 5 seconds

--- Invalidate caches for a buffer (useful when refreshing manually or after git operations)
--- @param bufnr? number
function M.invalidate_cache(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  diff_compute_cache[bufnr] = nil
  if vim.api.nvim_buf_is_valid(bufnr) then
    local file_path = vim.api.nvim_buf_get_name(bufnr)
    if file_path ~= "" then
      for k, _ in pairs(git_head_cache) do
        if vim.startswith(k, file_path .. ":") then
          git_head_cache[k] = nil
        end
      end
    end
  end
end

--- Fetch base lines from git (or disk fallback) for a buffer
--- @param bufnr number
--- @param base_ref? string
--- @return string[]|nil old_lines, string source_label, table|nil ginfo
function M.get_base_lines(bufnr, base_ref)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil, "none", nil
  end

  base_ref = base_ref or (diff_states[bufnr] and diff_states[bufnr].base_ref) or get_diff_opts().base_ref

  -- REQ-06: Support "checkpoint" (Since Last Review) base even for unnamed buffers
  if base_ref == "checkpoint" then
    local cp_lines = checkpoint.get_checkpoint_lines(bufnr)
    if cp_lines then
      return cp_lines, "checkpoint", nil
    end
    -- Fallback to git HEAD if no checkpoint exists yet
    base_ref = "HEAD"
  end

  local file_path = vim.api.nvim_buf_get_name(bufnr)
  if file_path == "" then
    return nil, "none", nil
  end

  local now = vim.uv.hrtime()

  local ginfo = git_file_cache[file_path]
  if not ginfo then
    local dir = vim.fs.dirname(file_path)
    local is_git = vim.fn.system(string.format("git -C %s rev-parse --is-inside-work-tree 2>/dev/null", vim.fn.shellescape(dir))):match("true") ~= nil
    local rel_path = ""
    if is_git then
      rel_path = vim.fn.system(string.format("git -C %s ls-files --full-name %s 2>/dev/null", vim.fn.shellescape(dir), vim.fn.shellescape(file_path))):gsub("%s+$", "")
    end
    ginfo = { is_git = is_git, dir = dir, rel_path = rel_path }
    git_file_cache[file_path] = ginfo
  end

  if ginfo.is_git and ginfo.rel_path ~= "" then
    local head_key = file_path .. ":" .. base_ref
    local hcache = git_head_cache[head_key]
    local old_lines = nil
    if hcache and (now - hcache.ts) < GIT_HEAD_TTL_NS then
      old_lines = hcache.old_lines
    else
      local old_content = vim.fn.system(string.format("git -C %s show %s:%s 2>/dev/null", vim.fn.shellescape(ginfo.dir), vim.fn.shellescape(base_ref), vim.fn.shellescape(ginfo.rel_path)))
      if vim.v.shell_error == 0 then
        old_lines = vim.split(old_content, "\n", { plain = true })
        if old_lines[#old_lines] == "" then
          table.remove(old_lines, #old_lines)
        end
      end
      git_head_cache[head_key] = { old_lines = old_lines, ts = now }
    end
    if old_lines then
      return old_lines, "git:" .. base_ref, ginfo
    end
  end

  if vim.fn.filereadable(file_path) == 1 then
    return vim.fn.readfile(file_path), "disk", ginfo
  end

  return nil, "none", ginfo
end

--- Extract diff against git HEAD (or base_ref) with disk fallback
--- @param bufnr number
--- @param base_ref? string (e.g. "HEAD")
--- @return table hunks, table stats
function M.compute_diff(bufnr, base_ref)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return {}, { added = 0, modified = 0, deleted = 0 }
  end
  base_ref = base_ref or (diff_states[bufnr] and diff_states[bufnr].base_ref) or get_diff_opts().base_ref
  local file_path = vim.api.nvim_buf_get_name(bufnr)
  if file_path == "" and base_ref ~= "checkpoint" then
    return {}, { added = 0, modified = 0, deleted = 0 }
  end
  local tick = vim.api.nvim_buf_get_changedtick(bufnr)
  local now = vim.uv.hrtime()
  local dc = diff_compute_cache[bufnr]
  if dc and dc.tick == tick and dc.base_ref == base_ref and (now - dc.ts) < GIT_HEAD_TTL_NS then
    return dc.hunks, dc.stats
  end

  local cur_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local old_lines, _ = M.get_base_lines(bufnr, base_ref)

  local hunks, stats
  if old_lines then
    hunks, stats = M.diff_lines(old_lines, cur_lines)
  else
    hunks, stats = {}, { added = 0, modified = 0, deleted = 0 }
  end

  diff_compute_cache[bufnr] = {
    tick = tick,
    base_ref = base_ref,
    ts = now,
    hunks = hunks,
    stats = stats,
    old_lines = old_lines,
    sec_diffs = nil,
  }
  return hunks, stats
end

--- Get diff stats aggregated by section heading
--- @param bufnr number
--- @return table<number, table> section_diffs (heading_lnum -> { added, modified, deleted })
function M.get_section_diffs(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return {}
  end
  local hunks, _ = M.compute_diff(bufnr)
  local dc = diff_compute_cache[bufnr]
  if dc and dc.sec_diffs then
    return dc.sec_diffs
  end
  local analysis = analyzer.analyze(bufnr)
  local sections = analysis.sections or {}
  local sec_diffs = {}

  if #sections == 0 then
    return sec_diffs
  end

  for _, s in ipairs(sections) do
    sec_diffs[s.lnum] = { added = 0, modified = 0, deleted = 0, count = 0 }
  end

  for _, h in ipairs(hunks) do
    local target_sec = nil
    for _, s in ipairs(sections) do
      if h.start_line >= s.lnum and h.start_line <= s.end_lnum then
        target_sec = s
        break
      end
    end

    if target_sec then
      local sd = sec_diffs[target_sec.lnum]
      if sd then
        if h.type == "add" then
          sd.added = sd.added + h.new_count
        elseif h.type == "delete" then
          sd.deleted = sd.deleted + h.old_count
        else
          sd.modified = sd.modified + math.max(h.new_count, h.old_count)
        end
        sd.count = sd.count + 1
      end
    end
  end

  if dc then
    dc.sec_diffs = sec_diffs
  end
  return sec_diffs
end

--- Attach live auto-refresh autocmds for a buffer with diff mode active
local function attach_live_refresh(bufnr)
  pcall(vim.api.nvim_clear_autocmds, { group = DIFF_AUGROUP, buffer = bufnr })
  vim.api.nvim_create_autocmd({ "BufWritePost", "InsertLeave", "TextChanged" }, {
    group = DIFF_AUGROUP,
    buffer = bufnr,
    callback = function()
      local st = diff_states[bufnr]
      if st and st.enabled and vim.api.nvim_buf_is_valid(bufnr) then
        M.render(bufnr, { base_ref = st.base_ref })
      end
    end,
  })
end

--- Render rich live diff indicators in buffer (tinted lines, word diffs, ghost deleted lines)
--- @param bufnr? number
--- @param opts? table { base_ref?: string, show_inline_deleted?: boolean }
function M.render(bufnr, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then return end

  opts = opts or {}
  local cfg = get_diff_opts()
  local prev = diff_states[bufnr] or {}
  local base_ref = opts.base_ref or prev.base_ref or cfg.base_ref
  local show_inline_deleted = opts.show_inline_deleted
  if show_inline_deleted == nil then
    if prev.show_inline_deleted ~= nil then
      show_inline_deleted = prev.show_inline_deleted
    else
      show_inline_deleted = cfg.show_inline_deleted
    end
  end

  pcall(vim.api.nvim_buf_clear_namespace, bufnr, NS_DIFF, 0, -1)

  local hunks, stats = M.compute_diff(bufnr, base_ref)
  diff_states[bufnr] = {
    enabled = true,
    base_ref = base_ref,
    show_inline_deleted = show_inline_deleted,
    changed_only = prev.changed_only == true,
    hunks = hunks,
    stats = stats,
  }
  attach_live_refresh(bufnr)

  if #hunks == 0 then
    return
  end

  local line_count = vim.api.nvim_buf_line_count(bufnr)
  local max_ghost = cfg.max_ghost_lines

  for _, h in ipairs(hunks) do
    local s_line = math.min(math.max(0, h.start_line - 1), math.max(0, line_count - 1))
    local e_line = math.min(math.max(s_line, h.end_line - 1), math.max(0, line_count - 1))

    if h.type == "add" then
      for l = s_line, e_line do
        local ext_opts = {
          sign_text = "▎+",
          sign_hl_group = "SuperMarkdownDiffSignAdd",
          priority = 90,
        }
        if cfg.line_highlights then
          ext_opts.line_hl_group = "SuperMarkdownDiffAddLine"
        end
        pcall(vim.api.nvim_buf_set_extmark, bufnr, NS_DIFF, l, 0, ext_opts)
      end
      pcall(vim.api.nvim_buf_set_extmark, bufnr, NS_DIFF, s_line, 0, {
        virt_text = { { string.format(" 󰐕 +%d Added ", h.new_count), "SuperMarkdownDiffBadgeAdd" } },
        virt_text_pos = "eol",
        priority = 95,
      })
    elseif h.type == "change" then
      -- Compute paired word-level diffs for modified lines
      local paired = math.min(#(h.old_lines or {}), #(h.new_lines or {}))
      local word_diffs = {}
      if cfg.word_diff then
        for i = 1, paired do
          word_diffs[i] = M.compute_word_diff(h.old_lines[i], h.new_lines[i])
        end
      end

      for l = s_line, e_line do
        local ext_opts = {
          sign_text = "▎~",
          sign_hl_group = "SuperMarkdownDiffSignChange",
          priority = 90,
        }
        if cfg.line_highlights then
          ext_opts.line_hl_group = "SuperMarkdownDiffChangeLine"
        end
        pcall(vim.api.nvim_buf_set_extmark, bufnr, NS_DIFF, l, 0, ext_opts)

        -- Apply word-level inline highlights on the modified line
        local rel_idx = (l - s_line) + 1
        local wd = word_diffs[rel_idx]
        if wd and #wd.new_spans > 0 then
          local buf_line = vim.api.nvim_buf_get_lines(bufnr, l, l + 1, false)[1] or ""
          local blen = #buf_line
          for _, span in ipairs(wd.new_spans) do
            local sc = math.min(span[1], blen)
            local ec = math.min(span[2], blen)
            if ec > sc then
              pcall(vim.api.nvim_buf_set_extmark, bufnr, NS_DIFF, l, sc, {
                end_col = ec,
                hl_group = "SuperMarkdownDiffChangeWord",
                priority = 110,
              })
            end
          end
        end
      end

      -- Show ghost virtual lines with the previous (old) text right above the modified hunk
      local virt_lines = nil
      if show_inline_deleted and h.old_lines and #h.old_lines > 0 then
        virt_lines = {}
        local shown = math.min(#h.old_lines, max_ghost)
        for i = 1, shown do
          local wd = word_diffs[i]
          table.insert(virt_lines, build_ghost_line_chunks("  - ", h.old_lines[i], wd and wd.old_spans or nil))
        end
        if #h.old_lines > max_ghost then
          table.insert(virt_lines, {
            { string.format("  … +%d more previous line(s) (press <leader>mdc or <leader>mds)", #h.old_lines - max_ghost), "Comment" },
          })
        end
      end

      local header_ext = {
        virt_text = {
          { string.format(" 󰜥 ~%d Modified (-%d/+%d) ", math.max(h.old_count, h.new_count), h.old_count, h.new_count), "SuperMarkdownDiffBadgeChange" },
        },
        virt_text_pos = "eol",
        priority = 95,
      }
      if virt_lines and #virt_lines > 0 then
        header_ext.virt_lines = virt_lines
        header_ext.virt_lines_above = true
      end
      pcall(vim.api.nvim_buf_set_extmark, bufnr, NS_DIFF, s_line, 0, header_ext)
    elseif h.type == "delete" then
      local virt_lines = {}
      if show_inline_deleted and h.old_lines and #h.old_lines > 0 then
        local shown = math.min(#h.old_lines, max_ghost)
        for i = 1, shown do
          table.insert(virt_lines, build_ghost_line_chunks("  - ", h.old_lines[i], nil))
        end
        if #h.old_lines > max_ghost then
          table.insert(virt_lines, {
            { string.format("  … +%d more deleted line(s)", #h.old_lines - max_ghost), "Comment" },
          })
        end
      else
        table.insert(virt_lines, {
          { string.format("  ▾ %d line(s) deleted here (press <leader>mdi to preview)", h.old_count), "SuperMarkdownDiffBadgeDelete" },
        })
      end

      pcall(vim.api.nvim_buf_set_extmark, bufnr, NS_DIFF, s_line, 0, {
        sign_text = "▎-",
        sign_hl_group = "SuperMarkdownDiffSignDelete",
        virt_lines = virt_lines,
        virt_lines_above = not h.at_eof,
        priority = 95,
      })
    end
  end
end

function M.is_enabled(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local st = diff_states[bufnr]
  return st ~= nil and st.enabled == true
end

--- Clear diff indicators
--- @param bufnr? number
function M.clear(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  pcall(vim.api.nvim_buf_clear_namespace, bufnr, NS_DIFF, 0, -1)
  pcall(vim.api.nvim_clear_autocmds, { group = DIFF_AUGROUP, buffer = bufnr })
  if diff_states[bufnr] then
    diff_states[bufnr].enabled = false
  end
end

--- Toggle diff indicators
--- @param bufnr? number
--- @param base_ref? string
--- @return boolean new_state
function M.toggle(bufnr, base_ref)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local st = diff_states[bufnr]
  if st and st.enabled and not base_ref then
    M.clear(bufnr)
    vim.notify("SuperMarkdown Spec Diff: Disabled 󰄱", vim.log.levels.INFO)
    return false
  else
    M.invalidate_cache(bufnr)
    M.render(bufnr, { base_ref = base_ref })
    local s = (diff_states[bufnr] and diff_states[bufnr].stats) or {}
    local ref = (diff_states[bufnr] and diff_states[bufnr].base_ref) or "HEAD"
    vim.notify(
      string.format("SuperMarkdown Spec Diff (%s): Active 󰄵 (+%d ~%d -%d changes)", ref, s.added or 0, s.modified or 0, s.deleted or 0),
      vim.log.levels.INFO
    )
    return true
  end
end

--- Toggle inline ghost deleted/old lines in the active diff view
--- @param bufnr? number
--- @return boolean new_show_state
function M.toggle_inline_deleted(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local st = diff_states[bufnr]
  local cur = st and st.show_inline_deleted
  if cur == nil then
    cur = get_diff_opts().show_inline_deleted
  end
  local next_val = not cur
  M.render(bufnr, { show_inline_deleted = next_val })
  vim.notify(
    string.format("SuperMarkdown Diff Inline Previous Lines: %s", next_val and "Shown 󰄵" or "Hidden 󰄱"),
    vim.log.levels.INFO
  )
  return next_val
end

--- Jump to next changed block
--- @param bufnr? number
function M.jump_next(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local hunks, _ = M.compute_diff(bufnr)
  if #hunks == 0 then
    vim.notify("SuperMarkdown: No changes detected against git HEAD", vim.log.levels.INFO)
    return
  end

  local cur_line = vim.api.nvim_win_get_cursor(0)[1]
  for _, h in ipairs(hunks) do
    if h.start_line > cur_line then
      vim.api.nvim_win_set_cursor(0, { h.start_line, 0 })
      vim.cmd("normal! zvzz")
      return
    end
  end

  vim.api.nvim_win_set_cursor(0, { hunks[1].start_line, 0 })
  vim.cmd("normal! zvzz")
end

--- Jump to previous changed block
--- @param bufnr? number
function M.jump_prev(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local hunks, _ = M.compute_diff(bufnr)
  if #hunks == 0 then
    vim.notify("SuperMarkdown: No changes detected against git HEAD", vim.log.levels.INFO)
    return
  end

  local cur_line = vim.api.nvim_win_get_cursor(0)[1]
  for i = #hunks, 1, -1 do
    local h = hunks[i]
    if h.start_line < cur_line then
      vim.api.nvim_win_set_cursor(0, { h.start_line, 0 })
      vim.cmd("normal! zvzz")
      return
    end
  end

  local last = hunks[#hunks]
  vim.api.nvim_win_set_cursor(0, { last.start_line, 0 })
  vim.cmd("normal! zvzz")
end

--- Close an active rendered side-by-side diff session cleanly
--- @param tabpage? number
function M.close_diff_split(tabpage)
  tabpage = tabpage or vim.api.nvim_get_current_tabpage()
  local sess = split_sessions[tabpage]
  if not sess then return false end
  split_sessions[tabpage] = nil

  if sess.source_win and vim.api.nvim_win_is_valid(sess.source_win) then
    pcall(vim.api.nvim_win_call, sess.source_win, function()
      vim.cmd("diffoff")
    end)
  end
  if sess.base_win and vim.api.nvim_win_is_valid(sess.base_win) then
    pcall(vim.api.nvim_win_call, sess.base_win, function()
      vim.cmd("diffoff")
    end)
  end

  -- Close the diff tab if we created a dedicated tab, else just close base_win
  if vim.api.nvim_tabpage_is_valid(tabpage) and #vim.api.nvim_list_tabpages() > 1 then
    pcall(vim.cmd, "tabclose")
  elseif sess.base_win and vim.api.nvim_win_is_valid(sess.base_win) then
    pcall(vim.api.nvim_win_close, sess.base_win, true)
  end

  if sess.base_buf and vim.api.nvim_buf_is_valid(sess.base_buf) then
    pcall(vim.api.nvim_buf_delete, sess.base_buf, { force = true })
  end

  if sess.prev_tab and vim.api.nvim_tabpage_is_valid(sess.prev_tab) then
    pcall(vim.api.nvim_set_current_tabpage, sess.prev_tab)
  end

  return true
end

--- Open a native rendered side-by-side diff tab (Left: git base ref, Right: live editable spec)
--- Both panes are rendered with super-markdown and synced via Neovim's native diffthis.
--- @param bufnr? number
--- @param base_ref? string
--- @return table|nil session
function M.open_diff_split(bufnr, base_ref)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then return nil end

  -- If already inside a diff split tab, toggle it closed
  local cur_tab = vim.api.nvim_get_current_tabpage()
  if split_sessions[cur_tab] then
    M.close_diff_split(cur_tab)
    return nil
  end

  base_ref = base_ref or get_diff_opts().base_ref
  M.invalidate_cache(bufnr)
  local old_lines, source_label = M.get_base_lines(bufnr, base_ref)
  if not old_lines then
    vim.notify("SuperMarkdown: Could not load base version (" .. base_ref .. ") for side-by-side diff", vim.log.levels.WARN)
    return nil
  end

  local file_name = vim.fs.basename(vim.api.nvim_buf_get_name(bufnr))
  if file_name == "" then file_name = "SPEC.md" end

  local prev_tab = cur_tab
  vim.cmd("tabnew")
  local diff_tab = vim.api.nvim_get_current_tabpage()
  local right_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(right_win, bufnr)

  -- Create left read-only scratch buffer with the base ref content
  local base_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[base_buf].bufhidden = "wipe"
  vim.bo[base_buf].buftype = "nofile"
  vim.bo[base_buf].swapfile = false
  vim.bo[base_buf].modifiable = true
  vim.api.nvim_buf_set_lines(base_buf, 0, -1, false, old_lines)
  vim.bo[base_buf].modifiable = false
  vim.bo[base_buf].readonly = true
  pcall(vim.api.nvim_buf_set_name, base_buf, string.format("supermarkdown://%s/%s", source_label, file_name))

  -- Open left vertical split for base version
  vim.cmd("leftabove vsplit")
  local left_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(left_win, base_buf)

  -- Enable markdown filetype & super-markdown rendering on the base buffer
  vim.bo[base_buf].filetype = "markdown"
  pcall(function()
    local render = require("super-markdown.render")
    render.render(base_buf)
    render.render(bufnr)
  end)

  -- Enable Neovim native diff mode on both panes
  vim.api.nvim_win_call(left_win, function()
    vim.cmd("diffthis")
    pcall(vim.api.nvim_set_option_value, "wrap", true, { win = left_win })
  end)
  vim.api.nvim_win_call(right_win, function()
    vim.cmd("diffthis")
    pcall(vim.api.nvim_set_option_value, "wrap", true, { win = right_win })
  end)

  -- Focus the editable right pane
  vim.api.nvim_set_current_win(right_win)

  local sess = {
    tab = diff_tab,
    prev_tab = prev_tab,
    source_buf = bufnr,
    source_win = right_win,
    base_buf = base_buf,
    base_win = left_win,
    base_ref = base_ref,
  }
  split_sessions[diff_tab] = sess

  -- Convenient review & close keymaps on the read-only left pane
  local review = require("super-markdown.spec.review")
  local left_opts = { buffer = base_buf, silent = true, nowait = true }
  vim.keymap.set("n", "q", function() M.close_diff_split(diff_tab) end, left_opts)
  vim.keymap.set("n", "a", function()
    local line = vim.api.nvim_win_get_cursor(right_win)[1]
    review.review_approve(bufnr, line)
    vim.cmd("diffupdate")
  end, left_opts)
  vim.keymap.set("n", "x", function()
    local line = vim.api.nvim_win_get_cursor(right_win)[1]
    review.review_reject(bufnr, nil, line)
    vim.cmd("diffupdate")
  end, left_opts)
  vim.keymap.set("n", "?", function()
    local line = vim.api.nvim_win_get_cursor(right_win)[1]
    review.review_question(bufnr, nil, line)
    vim.cmd("diffupdate")
  end, left_opts)
  vim.keymap.set("n", "e", function()
    review.export_feedback_prompt(bufnr)
  end, left_opts)

  vim.notify(
    string.format("SuperMarkdown Side-by-Side Diff (%s ↔ Working) · Press 'q' in left pane or :SuperMarkdown diff_split to close", source_label),
    vim.log.levels.INFO
  )
  return sess
end

--- Open Agent Change Eyeballer Dashboard (with before/after lines & 1-key blessing/feedback)
--- @param bufnr? number
--- @param base_ref? string
function M.open_diff_dashboard(bufnr, base_ref)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  base_ref = base_ref or (diff_states[bufnr] and diff_states[bufnr].base_ref) or get_diff_opts().base_ref
  local hunks, stats = M.compute_diff(bufnr, base_ref)
  local analysis = analyzer.analyze(bufnr)
  local sec_diffs = M.get_section_diffs(bufnr)

  if dash_win and vim.api.nvim_win_is_valid(dash_win) then
    pcall(vim.api.nvim_win_close, dash_win, true)
  end

  dash_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[dash_buf].bufhidden = "wipe"
  vim.bo[dash_buf].filetype = "supermarkdown_diff"

  local lines = {
    " 󰜥 SuperMarkdown: Agent Spec Changes & Review HUD",
    "──────────────────────────────────────────────────────────────────────────",
    string.format(" 󰈙 Document: %s", vim.fs.basename(analysis.filename or "SPEC.md")),
    string.format(" 󰮍 Changes vs %s: +%d Added  ·  ~%d Modified  ·  -%d Deleted", base_ref, stats.added, stats.modified, stats.deleted),
    "──────────────────────────────────────────────────────────────────────────",
    "",
    " ## Sections Touched by Changes:",
  }

  local target_lines = {}
  local touched_count = 0
  for _, s in ipairs(analysis.sections or {}) do
    local sd = sec_diffs[s.lnum]
    if sd and (sd.added > 0 or sd.modified > 0 or sd.deleted > 0) then
      touched_count = touched_count + 1
      local item_line = #lines + 1
      target_lines[item_line] = s.lnum
      table.insert(lines, string.format("   ▶ %s%s  [+%d ~%d -%d] (Line %d)", string.rep("  ", s.level - 1), s.title, sd.added, sd.modified, sd.deleted, s.lnum))
    end
  end
  if touched_count == 0 then
    table.insert(lines, string.format("   (No sections modified — spec is in sync with %s)", base_ref))
  end

  table.insert(lines, "")
  table.insert(lines, " ## Detailed Change Hunks (press <CR> to jump, a/x/? to review):")

  if #hunks == 0 then
    table.insert(lines, "   (Clean working tree — no unstaged or uncommitted changes)")
  else
    for idx, h in ipairs(hunks) do
      local type_icon = (h.type == "add") and "󰐕 Added" or ((h.type == "change") and "󰜥 Modified" or "󰍴 Deleted")
      local h_header = string.format("   [%d] %s at Line %d (new:%d, old:%d)", idx, type_icon, h.start_line, h.new_count, h.old_count)
      local item_line = #lines + 1
      target_lines[item_line] = h.start_line
      table.insert(lines, h_header)

      -- Show removed/old lines first (-)
      for _, ol in ipairs(h.old_lines or {}) do
        if #lines < 220 then
          local lnum_idx = #lines + 1
          target_lines[lnum_idx] = h.start_line
          table.insert(lines, "       - " .. ol:sub(1, 76))
        end
      end
      -- Show added/new lines (+)
      for _, nl in ipairs(h.new_lines or {}) do
        if #lines < 220 then
          local lnum_idx = #lines + 1
          target_lines[lnum_idx] = h.start_line
          table.insert(lines, "       + " .. nl:sub(1, 76))
        end
      end
    end
  end

  table.insert(lines, "")
  table.insert(lines, "──────────────────────────────────────────────────────────────────────────")
  table.insert(lines, " [<CR>]: Jump · [a]: Approve · [x]: Reject · [?]: @agent · [s]: Side-by-Side · [e]: Export · [r]: Refresh · [q]: Close")

  vim.bo[dash_buf].modifiable = true
  vim.api.nvim_buf_set_lines(dash_buf, 0, -1, false, lines)
  vim.bo[dash_buf].modifiable = false

  local width = math.min(122, math.floor(vim.o.columns * 0.90))
  local height = math.min(#lines + 2, math.floor(vim.o.lines * 0.85))
  local row = math.floor((vim.o.lines - height) / 2)
  local col = math.floor((vim.o.columns - width) / 2)

  dash_win = vim.api.nvim_open_win(dash_buf, true, {
    relative = "editor",
    row = row,
    col = col,
    width = width,
    height = height,
    border = "rounded",
    title = " 󰜥 Spec Changes & Review HUD ",
    title_pos = "center",
  })

  pcall(vim.api.nvim_set_option_value, "cursorline", true, { win = dash_win })
  pcall(vim.api.nvim_set_option_value, "winhighlight", "Normal:NormalFloat,FloatBorder:SuperMarkdownReviewDiffMod", { win = dash_win })

  -- Rich color coding for Diff Eyeballer Dashboard
  local ns_id = vim.api.nvim_create_namespace("super_markdown_diff_dash_hl")
  vim.api.nvim_buf_clear_namespace(dash_buf, ns_id, 0, -1)

  local function add_hl(line_idx, start_col, end_col, hl)
    pcall(vim.api.nvim_buf_add_highlight, dash_buf, ns_id, hl, line_idx, start_col, end_col)
  end

  local function hl_pattern(line_idx, pattern, hl)
    local line_str = lines[line_idx + 1] or ""
    local s, e = line_str:find(pattern)
    while s do
      add_hl(line_idx, s - 1, e, hl)
      s, e = line_str:find(pattern, e + 1)
    end
  end

  add_hl(0, 0, -1, "SuperMarkdownReviewTitle")
  add_hl(1, 0, -1, "SuperMarkdownDivider")

  add_hl(2, 0, 14, "SuperMarkdownReviewLabel")
  add_hl(2, 14, -1, "SuperMarkdownReviewSectionTitle")

  add_hl(3, 0, 20, "SuperMarkdownReviewLabel")
  hl_pattern(3, "%+%d+%s+Added", "SuperMarkdownReviewDiffAdd")
  hl_pattern(3, "~%d+%s+Modified", "SuperMarkdownReviewDiffMod")
  hl_pattern(3, "%-%d+%s+Deleted", "SuperMarkdownReviewDiffDel")
  hl_pattern(3, "·", "SuperMarkdownDivider")

  add_hl(4, 0, -1, "SuperMarkdownDivider")

  for i, line in ipairs(lines) do
    local l_idx = i - 1
    if line:find("^%s*## Sections Touched") then
      add_hl(l_idx, 0, -1, "SuperMarkdownH2")
    elseif line:find("^%s*## Detailed Change Hunks") then
      add_hl(l_idx, 0, -1, "SuperMarkdownH2")
    elseif line:find("^%s*▶") then
      hl_pattern(l_idx, "▶", "SuperMarkdownReviewKeyNav")
      hl_pattern(l_idx, "%+%d+", "SuperMarkdownReviewDiffAdd")
      hl_pattern(l_idx, "~%d+", "SuperMarkdownReviewDiffMod")
      hl_pattern(l_idx, "%-%d+", "SuperMarkdownReviewDiffDel")
      hl_pattern(l_idx, "%(Line %d+%)", "Comment")
    elseif line:find("^%s*%[%d+%]%s+󰐕%s+Added") then
      hl_pattern(l_idx, "%[%d+%]", "SuperMarkdownReviewKeyNav")
      hl_pattern(l_idx, "󰐕%s+Added", "SuperMarkdownReviewDiffAdd")
      hl_pattern(l_idx, "at Line %d+", "SuperMarkdownInlineCode")
      hl_pattern(l_idx, "%(new:%d+, old:%d+%)", "Comment")
    elseif line:find("^%s*%[%d+%]%s+󰜥%s+Modified") then
      hl_pattern(l_idx, "%[%d+%]", "SuperMarkdownReviewKeyNav")
      hl_pattern(l_idx, "󰜥%s+Modified", "SuperMarkdownReviewDiffMod")
      hl_pattern(l_idx, "at Line %d+", "SuperMarkdownInlineCode")
      hl_pattern(l_idx, "%(new:%d+, old:%d+%)", "Comment")
    elseif line:find("^%s*%[%d+%]%s+󰍴%s+Deleted") then
      hl_pattern(l_idx, "%[%d+%]", "SuperMarkdownReviewKeyNav")
      hl_pattern(l_idx, "󰍴%s+Deleted", "SuperMarkdownReviewDiffDel")
      hl_pattern(l_idx, "at Line %d+", "SuperMarkdownInlineCode")
      hl_pattern(l_idx, "%(new:%d+, old:%d+%)", "Comment")
    elseif line:find("^%s*%+%s") then
      add_hl(l_idx, 0, -1, "SuperMarkdownDiffAddLine")
      hl_pattern(l_idx, "%+", "SuperMarkdownReviewDiffAdd")
    elseif line:find("^%s*%-%s") then
      add_hl(l_idx, 0, -1, "SuperMarkdownDiffDeleteLine")
      hl_pattern(l_idx, "%-", "SuperMarkdownReviewDiffDel")
    end
  end

  -- Bottom divider and footer
  add_hl(#lines - 2, 0, -1, "SuperMarkdownDivider")
  hl_pattern(#lines - 1, "%[<CR>%]", "SuperMarkdownReviewKeyNav")
  hl_pattern(#lines - 1, "%[a%]", "SuperMarkdownReviewKeyApprove")
  hl_pattern(#lines - 1, "%[x%]", "SuperMarkdownReviewKeyReject")
  hl_pattern(#lines - 1, "%[%?%]", "SuperMarkdownReviewKeyQuestion")
  hl_pattern(#lines - 1, "%[s%]", "SuperMarkdownReviewKeyNav")
  hl_pattern(#lines - 1, "%[e%]", "SuperMarkdownReviewKeyExport")
  hl_pattern(#lines - 1, "%[r%]", "SuperMarkdownReviewKeyNav")
  hl_pattern(#lines - 1, "%[q%]", "Comment")
  hl_pattern(#lines - 1, "·", "SuperMarkdownDivider")

  local function close_dash()
    if dash_win and vim.api.nvim_win_is_valid(dash_win) then
      vim.api.nvim_win_close(dash_win, true)
    end
  end

  local function get_target_lnum()
    if not (dash_win and vim.api.nvim_win_is_valid(dash_win)) then return nil end
    local cursor_row = vim.api.nvim_win_get_cursor(dash_win)[1]
    return target_lines[cursor_row]
  end

  local review = require("super-markdown.spec.review")
  local opts = { buffer = dash_buf, silent = true, nowait = true }

  vim.keymap.set("n", "q", close_dash, opts)
  vim.keymap.set("n", "<Esc>", close_dash, opts)
  vim.keymap.set("n", "r", function()
    M.invalidate_cache(bufnr)
    M.open_diff_dashboard(bufnr, base_ref)
  end, opts)
  vim.keymap.set("n", "<CR>", function()
    local target_lnum = get_target_lnum()
    if target_lnum then
      close_dash()
      vim.api.nvim_win_set_cursor(0, { target_lnum, 0 })
      vim.cmd("normal! zvzz")
    end
  end, opts)
  vim.keymap.set("n", "a", function()
    local target_lnum = get_target_lnum()
    if target_lnum then
      review.review_approve(bufnr, target_lnum)
      M.invalidate_cache(bufnr)
      M.open_diff_dashboard(bufnr, base_ref)
    end
  end, opts)
  vim.keymap.set("n", "x", function()
    local target_lnum = get_target_lnum()
    if target_lnum then
      close_dash()
      review.review_reject(bufnr, nil, target_lnum)
    end
  end, opts)
  vim.keymap.set("n", "?", function()
    local target_lnum = get_target_lnum()
    if target_lnum then
      close_dash()
      review.review_question(bufnr, nil, target_lnum)
    end
  end, opts)
  vim.keymap.set("n", "s", function()
    close_dash()
    M.open_diff_split(bufnr, base_ref)
  end, opts)
  vim.keymap.set("n", "e", function()
    close_dash()
    review.export_feedback_prompt(bufnr)
  end, opts)
end

--- Return active diff base mode ("checkpoint" or git ref like "HEAD")
--- @param bufnr number|nil
--- @return string base_ref
function M.get_base_mode(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  return (diff_states[bufnr] and diff_states[bufnr].base_ref) or get_diff_opts().base_ref
end

--- Set a human review checkpoint ("Since Last Review") and switch diff base to "checkpoint" (REQ-06)
--- @param bufnr number|nil
--- @param opts table|nil
function M.set_checkpoint(bufnr, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then return false end
  checkpoint.set_checkpoint(bufnr, opts)
  diff_states[bufnr] = diff_states[bufnr] or {}
  diff_states[bufnr].base_ref = "checkpoint"
  M.invalidate_cache(bufnr)
  if diff_states[bufnr].enabled then
    M.render(bufnr, { base_ref = "checkpoint" })
  end
  return true
end

--- Clear saved review checkpoint and revert diff base to git HEAD
--- @param bufnr number|nil
--- @param opts table|nil
function M.clear_checkpoint(bufnr, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  checkpoint.clear_checkpoint(bufnr, opts)
  if diff_states[bufnr] and diff_states[bufnr].base_ref == "checkpoint" then
    diff_states[bufnr].base_ref = "HEAD"
  end
  M.invalidate_cache(bufnr)
  if diff_states[bufnr] and diff_states[bufnr].enabled then
    M.render(bufnr, { base_ref = "HEAD" })
  end
end

--- Toggle diff base between "HEAD" and "checkpoint" (Since Last Review) (REQ-06)
--- @param bufnr number|nil
function M.toggle_base_mode(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  diff_states[bufnr] = diff_states[bufnr] or {}
  local cur = M.get_base_mode(bufnr)
  if cur == "checkpoint" then
    diff_states[bufnr].base_ref = "HEAD"
    M.invalidate_cache(bufnr)
    M.render(bufnr, { base_ref = "HEAD" })
    vim.notify("SuperMarkdown Diff Base ➔ git HEAD", vim.log.levels.INFO)
  else
    if not checkpoint.has_checkpoint(bufnr) then
      checkpoint.set_checkpoint(bufnr, { silent = true })
      vim.notify("SuperMarkdown: Created initial Review Checkpoint ('Since Last Review') 󰄵", vim.log.levels.INFO)
    else
      vim.notify("SuperMarkdown Diff Base ➔ Since Last Review (Checkpoint) 󰄵", vim.log.levels.INFO)
    end
    diff_states[bufnr].base_ref = "checkpoint"
    M.invalidate_cache(bufnr)
    M.render(bufnr, { base_ref = "checkpoint" })
  end
end

--- Find the diff hunk covering or nearest to `lnum`
--- @param bufnr number|nil
--- @param lnum number|nil 1-indexed line number
--- @return table|nil hunk, number|nil idx
function M.get_hunk_at(bufnr, lnum)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  lnum = lnum or vim.api.nvim_win_get_cursor(0)[1]
  local hunks = M.compute_diff(bufnr)
  if not hunks or #hunks == 0 then return nil, nil end

  for idx, h in ipairs(hunks) do
    local s = h.start_line or h.new_start or 1
    local e = h.end_line or (s + math.max(0, (h.new_count or 1) - 1))
    if lnum >= s and lnum <= e then
      return h, idx
    end
  end
  -- Fallback: nearest hunk within 2 lines (useful for deleted hunks anchored above/below)
  local best_h, best_i, best_d = nil, nil, 3
  for idx, h in ipairs(hunks) do
    local d = math.abs(lnum - (h.start_line or h.new_start or 1))
    if d < best_d then
      best_d = d
      best_h = h
      best_i = idx
    end
  end
  return best_h, best_i
end

--- Accept the diff hunk under cursor (advances only this hunk in the review checkpoint) (REQ-06)
--- @param bufnr number|nil
--- @param lnum number|nil
--- @return boolean ok
function M.accept_hunk_at_cursor(bufnr, lnum)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local hunk = M.get_hunk_at(bufnr, lnum)
  if not hunk then
    vim.notify("SuperMarkdown: No diff hunk at cursor to accept.", vim.log.levels.INFO)
    return false
  end
  local base_lines = M.get_base_lines(bufnr)
  local ok = checkpoint.accept_hunk(bufnr, hunk, base_lines)
  if ok then
    diff_states[bufnr] = diff_states[bufnr] or {}
    diff_states[bufnr].base_ref = "checkpoint"
    M.invalidate_cache(bufnr)
    M.render(bufnr, { base_ref = "checkpoint" })
    vim.notify(string.format("SuperMarkdown: Accepted hunk at L%d into review checkpoint 󰄵", hunk.start_line or hunk.new_start or 1), vim.log.levels.INFO)
  end
  return ok
end

--- Revert the diff hunk under cursor back to its base/checkpoint lines (REQ-06)
--- @param bufnr number|nil
--- @param lnum number|nil
--- @return boolean ok
function M.revert_hunk_at_cursor(bufnr, lnum)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local hunk = M.get_hunk_at(bufnr, lnum)
  if not hunk then
    vim.notify("SuperMarkdown: No diff hunk at cursor to revert.", vim.log.levels.INFO)
    return false
  end
  local ok = checkpoint.revert_hunk(bufnr, hunk)
  if ok then
    M.invalidate_cache(bufnr)
    if diff_states[bufnr] and diff_states[bufnr].enabled then
      M.render(bufnr)
    end
    vim.notify(string.format("SuperMarkdown: Reverted hunk at L%d to base 󰕌", hunk.start_line or hunk.new_start or 1), vim.log.levels.INFO)
  end
  return ok
end

--- Return whether Changed-Only View (auto-fold unchanged sections) is active for buffer (REQ-07)
--- @param bufnr number|nil
--- @return boolean
function M.is_changed_only(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  return diff_states[bufnr] ~= nil and diff_states[bufnr].changed_only == true
end

--- Toggle Changed-Only View: folds all unchanged sections across editor, preview & TOC sidebar (REQ-07)
--- Keeps changed sections and stale-approved sections expanded.
--- @param bufnr number|nil
--- @return boolean active
function M.toggle_changed_only(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then return false end
  diff_states[bufnr] = diff_states[bufnr] or {}
  local next_state = not (diff_states[bufnr].changed_only == true)
  diff_states[bufnr].changed_only = next_state

  local folds = require("super-markdown.folds")
  if not next_state then
    folds.expand_all()
    vim.notify("SuperMarkdown: Changed-Only View OFF (all sections expanded)", vim.log.levels.INFO)
    return false
  end

  if not diff_states[bufnr].enabled then
    M.render(bufnr)
  end

  local sec_diffs = M.get_section_diffs(bufnr)
  local analysis = analyzer.analyze(bufnr)
  local keep_set = {}
  local keep_count = 0

  for _, sec in ipairs(analysis.sections or {}) do
    local sd = sec_diffs[sec.lnum]
    local has_diff = sd and (sd.added > 0 or sd.modified > 0 or sd.deleted > 0)
    if has_diff or sec.approval_stale then
      keep_set[sec.lnum] = true
      keep_count = keep_count + 1
    end
  end

  if keep_count == 0 then
    diff_states[bufnr].changed_only = false
    vim.notify("SuperMarkdown: No changed or stale sections found — nothing to filter.", vim.log.levels.INFO)
    return false
  end

  folds.collapse_unchanged(bufnr, keep_set)
  vim.notify(
    string.format("SuperMarkdown: Changed-Only View ON — showing %d changed/stale section(s) (press ]c to jump)", keep_count),
    vim.log.levels.INFO
  )
  return true
end

--- Compute and display a compact AI-change digest when disk auto-refresh reloads external edits (REQ-11)
--- @param bufnr number
--- @param old_lines string[]
--- @param new_lines string[]
--- @param opts table|nil { silent?: boolean }
--- @return table digest
function M.summarize_reload_delta(bufnr, old_lines, new_lines, opts)
  opts = opts or {}
  local hunks, stats = M.diff_lines(old_lines or {}, new_lines or {})
  local total_delta = (stats.added or 0) + (stats.modified or 0) + (stats.deleted or 0)
  if total_delta == 0 then
    return { changed = false, sections = 0, added = 0, modified = 0, deleted = 0, diagrams = 0, reqs = 0 }
  end

  -- Map changed lines to sections, mermaid blocks, and new REQ-IDs
  local sec_lnums = {}
  local analysis = (bufnr and vim.api.nvim_buf_is_valid(bufnr)) and analyzer.analyze(bufnr) or nil
  local sections = (analysis and analysis.sections) or {}

  local mermaid_ranges = {}
  local in_mmd, mmd_start = false, 0
  for i, l in ipairs(new_lines or {}) do
    if not in_mmd and l:match("^%s*```%s*mermaid") then
      in_mmd = true
      mmd_start = i
    elseif in_mmd and l:match("^%s*```%s*$") then
      in_mmd = false
      table.insert(mermaid_ranges, { s = mmd_start, e = i })
    end
  end

  local changed_diagrams = {}
  local new_reqs = 0
  for _, h in ipairs(hunks) do
    local s = h.start_line or h.new_start or 1
    local e = h.end_line or (s + math.max(0, (h.new_count or 1) - 1))
    for _, sec in ipairs(sections) do
      if s <= sec.end_lnum and e >= sec.lnum then
        sec_lnums[sec.lnum] = true
      end
    end
    for idx, mr in ipairs(mermaid_ranges) do
      if s <= mr.e and e >= mr.s then
        changed_diagrams[idx] = true
      end
    end
    for _, nl in ipairs(h.new_lines or {}) do
      if nl:match("REQ%-%d+") or nl:match("AC%-%d+") then
        new_reqs = new_reqs + 1
      end
    end
  end

  local sec_count = 0
  for _ in pairs(sec_lnums) do sec_count = sec_count + 1 end
  local diag_count = 0
  for _ in pairs(changed_diagrams) do diag_count = diag_count + 1 end

  local extras = {}
  if new_reqs > 0 then
    table.insert(extras, string.format("%d REQ/AC", new_reqs))
  end
  if diag_count > 0 then
    table.insert(extras, string.format("%d diagram%s", diag_count, diag_count > 1 and "s" or ""))
  end
  local extra_str = #extras > 0 and (", " .. table.concat(extras, ", ")) or ""
  local msg = string.format(
    "󰚩 AI updated %d section%s (+%d ~%d -%d%s) · ]c to jump",
    math.max(1, sec_count),
    sec_count == 1 and "" or "s",
    stats.added or 0,
    stats.modified or 0,
    stats.deleted or 0,
    extra_str
  )

  if not opts.silent then
    vim.notify(msg, vim.log.levels.INFO)
  end
  return {
    changed = true,
    sections = sec_count,
    added = stats.added or 0,
    modified = stats.modified or 0,
    deleted = stats.deleted or 0,
    diagrams = diag_count,
    reqs = new_reqs,
    message = msg,
  }
end

return M
