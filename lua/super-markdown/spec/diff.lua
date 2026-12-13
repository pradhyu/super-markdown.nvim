local analyzer = require("super-markdown.spec.analyzer")
local checkpoint = require("super-markdown.spec.checkpoint")
local config = require("super-markdown.config")

local M = {}

local NS_DIFF = vim.api.nvim_create_namespace("super_markdown_spec_diff")
local DIFF_AUGROUP = vim.api.nvim_create_augroup("SuperMarkdownSpecDiffLive", { clear = true })

local diff_states = {} -- bufnr -> { enabled = bool, show_inline_deleted = bool, base_ref = string, hunks = {}, stats = {} }
local live_refresh_timers = {} -- bufnr -> uv_timer
local dash_win = nil
local dash_buf = nil
local split_sessions = {} -- tabpage -> { source_buf, source_win, base_buf, base_win, prev_tab }
local cache_generation = 0

function M.get_cache_generation()
  return cache_generation
end

--- Run git synchronously using direct argv execution (no /bin/sh shell fork)
--- @param args string[]
--- @param stdin_text? string
--- @return string stdout, integer code, string stderr
local function run_git_sync(args, stdin_text)
  if vim.system then
    local opts = { text = true, timeout = 4000 }
    if stdin_text ~= nil then
      opts.stdin = stdin_text
    end
    local ok, res = pcall(function()
      return vim.system(args, opts):wait()
    end)
    if ok and res then
      return res.stdout or "", res.code or 1, res.stderr or ""
    end
    return "", 1, ""
  end
  local out = stdin_text ~= nil and vim.fn.system(args, stdin_text) or vim.fn.system(args)
  return out or "", vim.v.shell_error, ""
end

--- Run git asynchronously using direct argv execution (never blocks Neovim UI)
--- @param args string[]
--- @param cb fun(stdout: string, code: integer)
local function run_git_async(args, cb)
  if vim.system then
    local ok = pcall(vim.system, args, { text = true, timeout = 4000 }, function(res)
      local out = (res and res.stdout) or ""
      local code = (res and res.code) or 1
      vim.schedule(function()
        pcall(cb, out, code)
      end)
    end)
    if ok then
      return
    end
  end
  local out, code = run_git_sync(args)
  vim.schedule(function()
    pcall(cb, out, code)
  end)
end

local function read_small_file(path, max_bytes)
  local uv = vim.uv or vim.loop
  if not uv or not uv.fs_open then return nil end
  local fd = uv.fs_open(path, "r", 438)
  if not fd then return nil end
  local data = uv.fs_read(fd, max_bytes or 1024, 0)
  uv.fs_close(fd)
  return data
end

--- Pure-libuv upward .git lookup (zero subprocesses)
--- @param dir string
--- @return string|nil root, string|nil git_dir
local function find_git_root_and_dir_fs(dir)
  local uv = vim.uv or vim.loop
  if not uv or not uv.fs_stat or not dir or dir == "" then
    return nil, nil
  end
  local cur = dir:gsub("/+$", "")
  if cur == "" then cur = "/" end
  for _ = 1, 64 do
    local dot_git = (cur == "/" and "/.git" or (cur .. "/.git"))
    local st = uv.fs_stat(dot_git)
    if st then
      local real_root = uv.fs_realpath and uv.fs_realpath(cur) or cur
      if st.type == "directory" then
        return real_root, real_root .. "/.git"
      elseif st.type == "file" then
        local content = read_small_file(dot_git, 1024)
        local gd = content and content:match("gitdir:%s*([^\r\n]+)")
        if gd and gd ~= "" then
          gd = vim.trim(gd)
          if gd:sub(1, 1) ~= "/" then
            gd = vim.fn.fnamemodify(real_root .. "/" .. gd, ":p"):gsub("/+$", "")
          end
          return real_root, gd
        end
        return real_root, nil
      end
    end
    if cur == "/" then break end
    local parent = cur:match("^(.+)/[^/]+$")
    if not parent or parent == "" then parent = "/" end
    if parent == cur then break end
    cur = parent
  end
  return nil, nil
end

--- Compute a cheap libuv mtime signature of the repository's git HEAD & index state.
--- Changes instantaneously on any `git add`/`commit`/`checkout`/`stage_hunk`, allowing
--- long-lived caching with zero periodic `git` stalls during normal typing.
--- @param git_dir string|nil
--- @return string|nil
local function git_state_sig(git_dir)
  local uv = vim.uv or vim.loop
  if not uv or not uv.fs_stat or not git_dir or git_dir == "" then
    return nil
  end
  local hst = uv.fs_stat(git_dir .. "/HEAD")
  local ist = uv.fs_stat(git_dir .. "/index")
  local head_m = hst and hst.mtime and (tostring(hst.mtime.sec) .. ":" .. tostring(hst.mtime.nsec)) or "0"
  local idx_m = ist and ist.mtime and (tostring(ist.mtime.sec) .. ":" .. tostring(ist.mtime.nsec)) or "0"
  local ref_m = "0"
  local head_txt = read_small_file(git_dir .. "/HEAD", 256)
  local ref_rel = head_txt and head_txt:match("^ref:%s*([^\r\n]+)")
  if ref_rel and ref_rel ~= "" then
    local rst = uv.fs_stat(git_dir .. "/" .. vim.trim(ref_rel))
    if rst and rst.mtime then
      ref_m = tostring(rst.mtime.sec) .. ":" .. tostring(rst.mtime.nsec)
    end
  end
  return head_m .. "|" .. idx_m .. "|" .. ref_m
end

local function get_diff_opts()
  local opts = (config.options and config.options.diff) or {}
  return {
    base_ref = opts.base_ref or "index",
    stage_on_accept = opts.stage_on_accept ~= false,
    auto_advance_on_triage = opts.auto_advance_on_triage ~= false,
    auto_checkpoint_on_dispatch = opts.auto_checkpoint_on_dispatch ~= false,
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
      local raw_sa = del_count == 0 and math.max(0, o_start - 1) or o_start
      local raw_sb = add_count == 0 and math.max(0, n_start - 1) or n_start
      table.insert(hunks, {
        type = h_type,
        start_line = at_eof and math.max(1, n_len) or math.max(1, n_start),
        end_line = at_eof and math.max(1, n_len) or math.max(n_start, n_end),
        at_eof = at_eof,
        old_start = o_start,
        old_count = del_count,
        new_count = add_count,
        raw_start_a = raw_sa,
        raw_count_a = del_count,
        raw_start_b = raw_sb,
        raw_count_b = add_count,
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
      raw_start_a = start_a,
      raw_count_a = count_a,
      raw_start_b = start_b,
      raw_count_b = count_b,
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

--- Compute token-level Jaccard similarity (0.0 - 1.0) between two lines for smart word-diff pairing
--- @param a string
--- @param b string
--- @return number
local function line_similarity(a, b)
  if not a or not b then return 0 end
  if a == b then return 1 end
  local set_a, count_a = {}, 0
  for w in a:lower():gmatch("[%w_]+") do
    if not set_a[w] then
      set_a[w] = true
      count_a = count_a + 1
    end
  end
  local set_b, count_b, inter = {}, 0, 0
  for w in b:lower():gmatch("[%w_]+") do
    if not set_b[w] then
      set_b[w] = true
      count_b = count_b + 1
      if set_a[w] then
        inter = inter + 1
      end
    end
  end
  local union = count_a + count_b - inter
  if union == 0 then return 0 end
  return inter / union
end

--- Pair old_lines and new_lines in a change hunk by similarity so inserted bullets or reflowed
--- paragraphs do not produce noisy cross-paired word diffs.
--- Returns { old_wd = { [old_idx] = wd }, new_wd = { [new_idx] = wd } }
--- @param old_lines string[]
--- @param new_lines string[]
--- @return table
function M.pair_word_diffs(old_lines, new_lines)
  local old_wd = {}
  local new_wd = {}
  local o_len = #(old_lines or {})
  local n_len = #(new_lines or {})
  if o_len == 0 or n_len == 0 then
    return { old_wd = old_wd, new_wd = new_wd }
  end

  if o_len == 1 and n_len == 1 then
    local wd = M.compute_word_diff(old_lines[1], new_lines[1])
    old_wd[1] = wd
    new_wd[1] = wd
    return { old_wd = old_wd, new_wd = new_wd }
  end

  -- Limit quadratic pairing for huge hunks
  if o_len > 40 or n_len > 40 then
    local paired = math.min(o_len, n_len)
    for i = 1, paired do
      if line_similarity(old_lines[i], new_lines[i]) >= 0.25 then
        local wd = M.compute_word_diff(old_lines[i], new_lines[i])
        old_wd[i] = wd
        new_wd[i] = wd
      end
    end
    return { old_wd = old_wd, new_wd = new_wd }
  end

  -- Greedy best-match pairing preserving monotonic preference on ties
  local used_old = {}
  local used_new = {}
  local candidates = {}
  for oi = 1, o_len do
    for ni = 1, n_len do
      local sim = line_similarity(old_lines[oi], new_lines[ni])
      if sim >= 0.25 then
        table.insert(candidates, { oi = oi, ni = ni, sim = sim, dist = math.abs(oi - ni) })
      end
    end
  end
  table.sort(candidates, function(x, y)
    if x.sim ~= y.sim then return x.sim > y.sim end
    return x.dist < y.dist
  end)

  for _, c in ipairs(candidates) do
    if not used_old[c.oi] and not used_new[c.ni] then
      used_old[c.oi] = true
      used_new[c.ni] = true
      local wd = M.compute_word_diff(old_lines[c.oi], new_lines[c.ni])
      old_wd[c.oi] = wd
      new_wd[c.ni] = wd
    end
  end

  return { old_wd = old_wd, new_wd = new_wd }
end

local git_file_cache = {} -- file_path -> { is_git = bool, dir = string, root = string, git_dir = string|nil, rel_path = string, tracked = bool }
local git_head_cache = {} -- key (file_path:base_ref) -> { old_lines = table|nil, ts = number, state_sig = string|nil, label = string|nil }
local git_head_inflight = {} -- head_key -> boolean
local merge_base_cache = {} -- root -> { sha = string|false, branch = string|nil, state_sig = string|nil, ts = number }
local staged_summary_cache = {} -- file_path -> { summary = table, state_sig = string|nil, ts = number }
local branches_cache = {} -- root -> { branches = string[], state_sig = string|nil, ts = number }
local branches_inflight = {} -- root -> boolean
local diff_compute_cache = {} -- bufnr -> { tick = number, base_ref = string, state_sig = string|nil, ts = number, hunks = table, stats = table, sec_diffs = table, old_lines = table|nil }
local GIT_HEAD_TTL_NS = 30 * 1e9 -- 30s fallback TTL when git_dir mtime unavailable
local BRANCHES_TTL_NS = 30 * 1e9

--- Resolve git repository info for a file path (pure-libuv git root + cached rel_path)
--- @param file_path string
--- @param force? boolean
--- @return table ginfo
local function get_git_info(file_path, force)
  if not file_path or file_path == "" then
    return { is_git = false, dir = "", root = "", git_dir = nil, rel_path = "", tracked = false }
  end
  if not force and git_file_cache[file_path] then
    return git_file_cache[file_path]
  end

  local dir = vim.fs.dirname(file_path)
  local root, git_dir = nil, nil
  if not vim.env.GIT_DIR and not vim.env.GIT_WORK_TREE then
    root, git_dir = find_git_root_and_dir_fs(dir)
  end
  if not root then
    local out, code = run_git_sync({ "git", "-C", dir, "rev-parse", "--show-toplevel" })
    if code == 0 then
      root = vim.trim(out)
      if root ~= "" then
        local _, gd = find_git_root_and_dir_fs(root)
        git_dir = gd
      end
    end
  end

  local is_git = (root ~= nil and root ~= "")
  local rel_path = ""
  local tracked = false

  if is_git then
    local ls_out, ls_code = run_git_sync({ "git", "-C", dir, "ls-files", "--full-name", "--", file_path })
    rel_path = (ls_code == 0) and vim.trim(ls_out) or ""
    if rel_path ~= "" then
      tracked = true
    else
      -- Untracked file inside git worktree: compute repo-relative path from toplevel
      local abs_file = vim.fn.fnamemodify(file_path, ":p")
      local norm_root = root:gsub("/+$", "") .. "/"
      if vim.startswith(abs_file, norm_root) then
        rel_path = abs_file:sub(#norm_root + 1)
      else
        local real_file = vim.uv.fs_realpath(abs_file) or abs_file
        local real_root = (vim.uv.fs_realpath(root) or root):gsub("/+$", "") .. "/"
        if vim.startswith(real_file, real_root) then
          rel_path = real_file:sub(#real_root + 1)
        end
      end
    end
  end

  local ginfo = { is_git = is_git, dir = dir, root = root or "", git_dir = git_dir, rel_path = rel_path, tracked = tracked }
  git_file_cache[file_path] = ginfo
  return ginfo
end

--- Resolve branch merge-base ref (main / master / origin/main / origin/master), cached per repo HEAD state
--- @param root string
--- @param git_dir? string
--- @return string|nil sha, string|nil branch_name
local function resolve_merge_base(root, git_dir)
  if not root or root == "" then return nil, nil end
  local now = vim.uv.hrtime()
  local sig = git_state_sig(git_dir)
  local cached = merge_base_cache[root]
  if cached then
    if (sig and cached.state_sig == sig) or (not sig and (now - cached.ts) < GIT_HEAD_TTL_NS) then
      if cached.sha == false then
        return nil, nil
      end
      return cached.sha, cached.branch
    end
  end
  for _, candidate in ipairs({ "main", "master", "origin/main", "origin/master" }) do
    local out, code = run_git_sync({ "git", "-C", root, "merge-base", "HEAD", candidate })
    local sha = vim.trim(out)
    if code == 0 and sha ~= "" then
      merge_base_cache[root] = { sha = sha, branch = candidate, state_sig = sig, ts = now }
      return sha, candidate
    end
  end
  merge_base_cache[root] = { sha = false, branch = nil, state_sig = sig, ts = now }
  return nil, nil
end

--- Invalidate caches for a buffer (useful when refreshing manually or after git operations)
--- @param bufnr? number
function M.invalidate_cache(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  diff_compute_cache[bufnr] = nil
  cache_generation = cache_generation + 1
  pcall(function()
    local focus_mod = require("super-markdown.focus")
    if focus_mod.invalidate_cache then
      focus_mod.invalidate_cache(bufnr)
    end
  end)
  if vim.api.nvim_buf_is_valid(bufnr) then
    local file_path = vim.api.nvim_buf_get_name(bufnr)
    if file_path ~= "" then
      local prev_ginfo = git_file_cache[file_path]
      if prev_ginfo and prev_ginfo.root ~= "" then
        merge_base_cache[prev_ginfo.root] = nil
        branches_cache[prev_ginfo.root] = nil
      end
      git_file_cache[file_path] = nil
      staged_summary_cache[file_path] = nil
      for k, _ in pairs(git_head_cache) do
        if vim.startswith(k, file_path .. ":") then
          git_head_cache[k] = nil
        end
      end
    end
  end
end

--- Clean up per-buffer caches and timers on BufWipeout
--- @param bufnr number
function M.cleanup_buffer(bufnr)
  if not bufnr then return end
  if live_refresh_timers[bufnr] then
    pcall(function()
      live_refresh_timers[bufnr]:stop()
      live_refresh_timers[bufnr]:close()
    end)
    live_refresh_timers[bufnr] = nil
  end
  diff_states[bufnr] = nil
  diff_compute_cache[bufnr] = nil
end

--- Notify TOC sidebar and preview pane to refresh after diff base / staging changes
--- @param bufnr number
local function notify_ui_refresh(bufnr)
  pcall(function()
    local toc_init = require("super-markdown.toc")
    if toc_init.invalidate_cache then
      toc_init.invalidate_cache(bufnr)
    end
  end)
  pcall(function()
    local sb = require("super-markdown.toc.sidebar")
    if sb.is_open and sb.is_open() then
      sb.refresh()
    end
  end)
  pcall(function()
    local pp = require("super-markdown.preview_pane")
    if pp.is_open and pp.is_open() and pp.refresh_diff then
      pp.refresh_diff(bufnr)
    end
  end)
end

local function parse_git_show_lines(old_content, code, ginfo, base_ref, label)
  if code == 0 then
    local old_lines = vim.split(old_content, "\n", { plain = true })
    if old_lines[#old_lines] == "" then
      table.remove(old_lines, #old_lines)
    end
    return old_lines, label
  end
  local out_label = label
  if not ginfo.tracked and (base_ref == "index" or base_ref == ":0" or base_ref == "HEAD") then
    out_label = "git:new-file"
  end
  return {}, out_label
end

local function is_cache_fresh(entry, state_sig, now, ttl_ns)
  if not entry then return false end
  if state_sig and entry.state_sig == state_sig then
    return true
  end
  if not state_sig and (now - (entry.ts or 0)) < (ttl_ns or GIT_HEAD_TTL_NS) then
    return true
  end
  return false
end

--- Trigger a non-blocking async git show refresh for (file_path, base_ref) with single-flight dedup
local function refresh_base_lines_async(bufnr, file_path, ginfo, base_ref, head_key, state_sig)
  if git_head_inflight[head_key] then return end
  git_head_inflight[head_key] = true

  local function run_show(show_spec, label)
    run_git_async({ "git", "-C", ginfo.root, "show", show_spec }, function(old_content, code)
      git_head_inflight[head_key] = nil
      local old_lines, final_label = parse_git_show_lines(old_content, code, ginfo, base_ref, label)
      git_head_cache[head_key] = {
        old_lines = old_lines,
        ts = vim.uv.hrtime(),
        state_sig = state_sig,
        label = final_label,
      }
      diff_compute_cache[bufnr] = nil
      staged_summary_cache[file_path] = nil
      cache_generation = cache_generation + 1
      if vim.api.nvim_buf_is_valid(bufnr) then
        pcall(function()
          local focus_mod = require("super-markdown.focus")
          if focus_mod.invalidate_cache then
            focus_mod.invalidate_cache(bufnr)
          end
        end)
        pcall(vim.cmd, "redrawstatus")
      end
    end)
  end

  if base_ref == "index" or base_ref == ":0" then
    run_show(":0:" .. ginfo.rel_path, "git:index")
  elseif base_ref == "merge-base" then
    -- Resolve merge-base candidates asynchronously
    local candidates = { "main", "master", "origin/main", "origin/master" }
    local function try_next(idx)
      local cand = candidates[idx]
      if not cand then
        merge_base_cache[ginfo.root] = { sha = false, branch = nil, state_sig = state_sig, ts = vim.uv.hrtime() }
        run_show("HEAD:" .. ginfo.rel_path, "git:HEAD")
        return
      end
      run_git_async({ "git", "-C", ginfo.root, "merge-base", "HEAD", cand }, function(out, code)
        local sha = vim.trim(out)
        if code == 0 and sha ~= "" then
          merge_base_cache[ginfo.root] = { sha = sha, branch = cand, state_sig = state_sig, ts = vim.uv.hrtime() }
          run_show(sha .. ":" .. ginfo.rel_path, "git:merge-base(" .. cand .. ")")
        else
          try_next(idx + 1)
        end
      end)
    end
    local cached_mb = merge_base_cache[ginfo.root]
    if cached_mb and is_cache_fresh(cached_mb, state_sig, vim.uv.hrtime(), GIT_HEAD_TTL_NS) then
      if cached_mb.sha and cached_mb.sha ~= false then
        run_show(cached_mb.sha .. ":" .. ginfo.rel_path, "git:merge-base(" .. (cached_mb.branch or "main") .. ")")
      else
        run_show("HEAD:" .. ginfo.rel_path, "git:HEAD")
      end
    else
      try_next(1)
    end
  else
    run_show(base_ref .. ":" .. ginfo.rel_path, "git:" .. base_ref)
  end
end

--- Fetch base lines from git (index, HEAD, merge-base, commit ref), checkpoint, or disk fallback
--- @param bufnr number
--- @param base_ref? string
--- @param opts? { non_blocking?: boolean }
--- @return string[]|nil old_lines, string source_label, table|nil ginfo
function M.get_base_lines(bufnr, base_ref, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil, "none", nil
  end
  opts = opts or {}

  base_ref = base_ref or (diff_states[bufnr] and diff_states[bufnr].base_ref) or get_diff_opts().base_ref

  -- REQ-06: Support "checkpoint" (Since Last Review) base even for unnamed buffers
  if base_ref == "checkpoint" then
    local cp_lines = checkpoint.get_checkpoint_lines(bufnr)
    if cp_lines then
      return cp_lines, "checkpoint", nil
    end
    -- Fallback to git index / HEAD if no checkpoint exists yet
    base_ref = "index"
  end

  local file_path = vim.api.nvim_buf_get_name(bufnr)
  if file_path == "" then
    return nil, "none", nil
  end

  local now = vim.uv.hrtime()
  local ginfo = get_git_info(file_path, false)

  if ginfo.is_git and ginfo.rel_path ~= "" then
    local head_key = file_path .. ":" .. base_ref
    local state_sig = git_state_sig(ginfo.git_dir)
    local hcache = git_head_cache[head_key]
    local old_lines = nil
    local label = "git:" .. base_ref
    if is_cache_fresh(hcache, state_sig, now, GIT_HEAD_TTL_NS) then
      old_lines = hcache.old_lines
      label = hcache.label or label
    elseif opts.non_blocking then
      -- Never block redraw/statusline/poll hot paths: return stale cache if present and refresh in background
      refresh_base_lines_async(bufnr, file_path, ginfo, base_ref, head_key, state_sig)
      if hcache and hcache.old_lines then
        return hcache.old_lines, hcache.label or label, ginfo
      end
      return nil, label, ginfo
    else
      local show_spec = nil
      if base_ref == "index" or base_ref == ":0" then
        show_spec = ":0:" .. ginfo.rel_path
        label = "git:index"
      elseif base_ref == "merge-base" then
        local mb_sha, mb_branch = resolve_merge_base(ginfo.root, ginfo.git_dir)
        if mb_sha then
          show_spec = mb_sha .. ":" .. ginfo.rel_path
          label = "git:merge-base(" .. (mb_branch or "main") .. ")"
        else
          show_spec = "HEAD:" .. ginfo.rel_path
          label = "git:HEAD"
        end
      else
        show_spec = base_ref .. ":" .. ginfo.rel_path
        label = "git:" .. base_ref
      end

      local old_content, code = run_git_sync({ "git", "-C", ginfo.root, "show", show_spec })
      old_lines, label = parse_git_show_lines(old_content, code, ginfo, base_ref, label)
      git_head_cache[head_key] = { old_lines = old_lines, ts = now, state_sig = state_sig, label = label }
    end
    if old_lines then
      return old_lines, label, ginfo
    end
  end

  if vim.fn.filereadable(file_path) == 1 then
    return vim.fn.readfile(file_path), "disk", ginfo
  end

  return nil, "none", ginfo
end

--- Compute staged summary (Git Index vs HEAD), cached per repository HEAD/index state
--- @param bufnr? number
--- @param opts? { non_blocking?: boolean }
--- @return table|nil { added, modified, deleted, hunk_count, hunks }
function M.get_staged_summary(bufnr, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then return nil end
  local file_path = vim.api.nvim_buf_get_name(bufnr)
  if file_path == "" then return nil end
  local ginfo = get_git_info(file_path, false)
  if not (ginfo.is_git and ginfo.rel_path ~= "") then return nil end

  local now = vim.uv.hrtime()
  local state_sig = git_state_sig(ginfo.git_dir)
  local sc = staged_summary_cache[file_path]
  if is_cache_fresh(sc, state_sig, now, GIT_HEAD_TTL_NS) then
    return sc.summary
  end

  local head_lines = M.get_base_lines(bufnr, "HEAD", opts)
  local index_lines = M.get_base_lines(bufnr, "index", opts)
  if opts and opts.non_blocking and (head_lines == nil or index_lines == nil) then
    return sc and sc.summary or nil
  end
  local hunks, stats = M.diff_lines(head_lines or {}, index_lines or {})
  local summary = {
    added = stats.added or 0,
    modified = stats.modified or 0,
    deleted = stats.deleted or 0,
    hunk_count = #hunks,
    hunks = hunks,
  }
  staged_summary_cache[file_path] = { summary = summary, state_sig = state_sig, ts = now }
  return summary
end

--- Extract diff against git HEAD (or base_ref) with disk fallback
--- @param bufnr number
--- @param base_ref? string (e.g. "HEAD")
--- @param opts? { non_blocking?: boolean }
--- @return table hunks, table stats
function M.compute_diff(bufnr, base_ref, opts)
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
  local ginfo = (file_path ~= "") and get_git_info(file_path, false) or nil
  local state_sig = (ginfo and ginfo.is_git) and git_state_sig(ginfo.git_dir) or nil
  local dc = diff_compute_cache[bufnr]
  if dc and dc.tick == tick and dc.base_ref == base_ref and is_cache_fresh(dc, state_sig, now, GIT_HEAD_TTL_NS) then
    return dc.hunks, dc.stats
  end

  local cur_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local old_lines, _ = M.get_base_lines(bufnr, base_ref, opts)
  if opts and opts.non_blocking and old_lines == nil then
    if dc and dc.base_ref == base_ref then
      return dc.hunks, dc.stats
    end
    return {}, { added = 0, modified = 0, deleted = 0 }
  end

  local hunks, stats
  if old_lines then
    hunks, stats = M.diff_lines(old_lines, cur_lines)
  else
    hunks, stats = {}, { added = 0, modified = 0, deleted = 0 }
  end

  diff_compute_cache[bufnr] = {
    tick = tick,
    base_ref = base_ref,
    state_sig = state_sig,
    ts = now,
    hunks = hunks,
    stats = stats,
    old_lines = old_lines,
    sec_diffs = nil,
  }
  return hunks, stats
end

--- Extract headings from a list of lines (ignoring fenced code blocks)
--- @param lines string[]
--- @return table[] headings ({ lnum, level, title, slug })
local function extract_headings(lines)
  local out = {}
  local in_code = false
  for i, l in ipairs(lines or {}) do
    if l:match("^%s*```") then
      in_code = not in_code
    elseif not in_code then
      local hashes, title = l:match("^(#+)%s+(.*)$")
      if hashes and #hashes <= 6 and title then
        local clean = vim.trim(title)
        table.insert(out, {
          lnum = i,
          level = #hashes,
          title = clean,
          slug = checkpoint.slugify(clean),
        })
      end
    end
  end
  return out
end

--- Detect added and deleted sections between base_ref and current buffer
--- @param bufnr number
--- @param base_ref? string
--- @return table { added_sections = {}, deleted_sections = {} }
function M.get_section_changes(bufnr, base_ref)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return { added_sections = {}, deleted_sections = {} }
  end
  local old_lines = M.get_base_lines(bufnr, base_ref)
  if not old_lines then
    return { added_sections = {}, deleted_sections = {} }
  end
  local cur_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local old_h = extract_headings(old_lines)
  local new_h = extract_headings(cur_lines)

  local old_slugs, new_slugs = {}, {}
  for _, h in ipairs(old_h) do old_slugs[h.slug] = true end
  for _, h in ipairs(new_h) do new_slugs[h.slug] = true end

  local added_sections = {}
  for _, h in ipairs(new_h) do
    if not old_slugs[h.slug] then
      table.insert(added_sections, h)
    end
  end
  local deleted_sections = {}
  for _, h in ipairs(old_h) do
    if not new_slugs[h.slug] then
      table.insert(deleted_sections, h)
    end
  end
  return { added_sections = added_sections, deleted_sections = deleted_sections }
end

--- Compute mermaid block line ranges in a buffer
--- @param lines string[]
--- @return table[] ranges ({ s, e })
local function get_mermaid_ranges(lines)
  local ranges = {}
  local in_mmd, mmd_start = false, 0
  for i, l in ipairs(lines or {}) do
    if not in_mmd and l:match("^%s*```%s*mermaid") then
      in_mmd = true
      mmd_start = i
    elseif in_mmd and l:match("^%s*```%s*$") then
      in_mmd = false
      table.insert(ranges, { s = mmd_start, e = i })
    end
  end
  return ranges
end

--- Classify a diff hunk semantically for human spec review triage
--- @param hunk table
--- @param analysis table|nil
--- @param mermaid_ranges table[]|nil
--- @return table { category, icon, label, hl, is_stale }
function M.classify_hunk(hunk, analysis, mermaid_ranges)
  local s = hunk.start_line or 1
  local e = hunk.end_line or s

  -- 1. Check if hunk overlaps a STALE APPROVAL section
  local is_stale = false
  if analysis and analysis.sections then
    for _, sec in ipairs(analysis.sections) do
      if sec.approval_stale and s <= sec.end_lnum and e >= sec.lnum then
        is_stale = true
        break
      end
    end
  end
  if is_stale then
    return { category = "STALE", icon = "󰀦", label = "STALE APPROVAL", hl = "SuperMarkdownReviewRejected", is_stale = true }
  end

  -- 2. Check if hunk overlaps a Mermaid diagram block
  for _, mr in ipairs(mermaid_ranges or {}) do
    if s <= mr.e and e >= mr.s then
      return { category = "DIAGRAM", icon = "󰡷", label = "DIAGRAM", hl = "SuperMarkdownSpecBadgeImpl", is_stale = false }
    end
  end

  local combined = {}
  for _, l in ipairs(hunk.old_lines or {}) do table.insert(combined, l) end
  for _, l in ipairs(hunk.new_lines or {}) do table.insert(combined, l) end

  local has_req, has_risk, has_table, has_task = false, false, false, false
  for _, l in ipairs(combined) do
    if l:match("REQ%-%d+") or l:match("AC%-%d+") or l:match("%f[%a]MUST%f[%A]") or l:match("%f[%a]SHALL%f[%A]") or l:match("%f[%a]NEVER%f[%A]") or l:match("%f[%a]REQUIRED%f[%A]") then
      has_req = true
    end
    local lower = l:lower()
    if lower:match("security") or lower:match("auth") or lower:match("token") or lower:match("secret") or lower:match("password")
      or lower:match("drop%s+table") or lower:match("migration") or lower:match("breaking") or lower:match("vulnerabilit")
      or lower:match("encrypt") or lower:match("rbac") or lower:match("permission") then
      has_risk = true
    end
    if l:match("^%s*|.*|") then
      has_table = true
    end
    if l:match("^%s*[-*+]%s+%[.%]") then
      has_task = true
    end
  end

  if has_req then
    return { category = "REQ", icon = "󰅒", label = "REQ/SPEC", hl = "SuperMarkdownSpecReqId", is_stale = false }
  elseif has_risk then
    return { category = "RISK", icon = "󰌾", label = "RISK/SEC", hl = "SuperMarkdownRiskHigh", is_stale = false }
  elseif has_table then
    return { category = "TABLE", icon = "󰓫", label = "TABLE", hl = "SuperMarkdownCalloutInfo", is_stale = false }
  elseif has_task then
    return { category = "TASK", icon = "󰄵", label = "TASK", hl = "SuperMarkdownCheckboxProgress", is_stale = false }
  end

  return { category = "PROSE", icon = "󰏫", label = "PROSE", hl = "Comment", is_stale = false }
end

--- Get diff stats aggregated by section heading (properly handles multi-section hunks)
--- @param bufnr number
--- @param base_ref? string
--- @return table<number, table> section_diffs (heading_lnum -> { added, modified, deleted, count })
function M.get_section_diffs(bufnr, base_ref)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return {}
  end
  local hunks, _ = M.compute_diff(bufnr, base_ref)
  local dc = diff_compute_cache[bufnr]
  if dc and dc.sec_diffs and (not base_ref or dc.base_ref == base_ref) then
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
    local hs = h.start_line or 1
    local he = h.end_line or hs
    for _, s in ipairs(sections) do
      if hs <= s.end_lnum and he >= s.lnum then
        local sd = sec_diffs[s.lnum]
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
  end

  if dc then
    dc.sec_diffs = sec_diffs
  end
  return sec_diffs
end

--- Internal helper to render diff extmarks into any target buffer (source or preview pane)
--- @param source_buf number
--- @param target_buf number
--- @param hunks table[]
--- @param cfg table
--- @param show_inline_deleted boolean
--- @param analysis table|nil
--- @param mermaid_ranges table[]|nil
--- Apply red delete/old-line highlights to the read-only left base buffer in side-by-side diff
--- @param base_buf number
--- @param hunks table[]
--- @param cfg table
local function apply_base_split_extmarks(base_buf, hunks, cfg)
  if not (base_buf and vim.api.nvim_buf_is_valid(base_buf)) then return end
  pcall(vim.api.nvim_buf_clear_namespace, base_buf, NS_DIFF, 0, -1)
  if not hunks or #hunks == 0 then return end

  local line_count = vim.api.nvim_buf_line_count(base_buf)
  if line_count == 0 then return end

  for _, h in ipairs(hunks) do
    if (h.type == "delete" or h.type == "change") and (h.old_count or 0) > 0 and h.old_start then
      local s_line = math.min(math.max(0, h.old_start - 1), line_count - 1)
      local e_line = math.min(math.max(s_line, h.old_start + h.old_count - 2), line_count - 1)
      local paired = { old_wd = {} }
      if h.type == "change" and cfg.word_diff then
        paired = M.pair_word_diffs(h.old_lines, h.new_lines)
      end

      for l = s_line, e_line do
        local ext_opts = {
          sign_text = "▎-",
          sign_hl_group = "SuperMarkdownDiffSignDelete",
          priority = 130,
        }
        if cfg.line_highlights ~= false then
          ext_opts.line_hl_group = "SuperMarkdownDiffSplitDelLine"
        end
        pcall(vim.api.nvim_buf_set_extmark, base_buf, NS_DIFF, l, 0, ext_opts)

        local rel_idx = (l - s_line) + 1
        local wd = paired.old_wd and paired.old_wd[rel_idx]
        if wd and wd.old_spans and #wd.old_spans > 0 then
          local buf_line = vim.api.nvim_buf_get_lines(base_buf, l, l + 1, false)[1] or ""
          local blen = #buf_line
          for _, span in ipairs(wd.old_spans) do
            local sc = math.min(span[1], blen)
            local ec = math.min(span[2], blen)
            if ec > sc then
              pcall(vim.api.nvim_buf_set_extmark, base_buf, NS_DIFF, l, sc, {
                end_col = ec,
                hl_group = "SuperMarkdownDiffSplitDelWord",
                priority = 140,
              })
            end
          end
        end
      end
    end
  end
end

local function apply_diff_extmarks(source_buf, target_buf, hunks, cfg, show_inline_deleted, analysis, mermaid_ranges, split_green_mode)
  pcall(vim.api.nvim_buf_clear_namespace, target_buf, NS_DIFF, 0, -1)
  if #hunks == 0 then return end

  local line_count = vim.api.nvim_buf_line_count(target_buf)
  local max_ghost = cfg.max_ghost_lines

  for _, h in ipairs(hunks) do
    local s_line = math.min(math.max(0, h.start_line - 1), math.max(0, line_count - 1))
    local e_line = math.min(math.max(s_line, h.end_line - 1), math.max(0, line_count - 1))
    local sem = M.classify_hunk(h, analysis, mermaid_ranges)
    local sem_tag = (sem.category ~= "PROSE") and string.format(" [%s %s]", sem.icon, sem.label) or ""

    if h.type == "add" then
      for l = s_line, e_line do
        local ext_opts = {
          sign_text = "▎+",
          sign_hl_group = "SuperMarkdownDiffSignAdd",
          priority = 130,
        }
        if cfg.line_highlights then
          ext_opts.line_hl_group = "SuperMarkdownDiffAddLine"
        end
        pcall(vim.api.nvim_buf_set_extmark, target_buf, NS_DIFF, l, 0, ext_opts)
      end
      local vt = { { string.format(" 󰐕 +%d Added ", h.new_count), "SuperMarkdownDiffBadgeAdd" } }
      if sem_tag ~= "" then
        table.insert(vt, { sem_tag, sem.hl })
      end
      pcall(vim.api.nvim_buf_set_extmark, target_buf, NS_DIFF, s_line, 0, {
        virt_text = vt,
        virt_text_pos = "eol",
        priority = 135,
      })
    elseif h.type == "change" then
      -- Compute similarity-paired word-level diffs for modified lines
      local paired = { old_wd = {}, new_wd = {} }
      if cfg.word_diff then
        paired = M.pair_word_diffs(h.old_lines, h.new_lines)
      end

      local change_line_hl = split_green_mode and "SuperMarkdownDiffSplitAddLine" or "SuperMarkdownDiffChangeLine"
      local change_word_hl = split_green_mode and "SuperMarkdownDiffSplitAddWord" or "SuperMarkdownDiffChangeWord"
      local change_sign_txt = split_green_mode and "▎+" or "▎~"
      local change_sign_hl = split_green_mode and "SuperMarkdownDiffSignAdd" or "SuperMarkdownDiffSignChange"

      for l = s_line, e_line do
        local ext_opts = {
          sign_text = change_sign_txt,
          sign_hl_group = change_sign_hl,
          priority = 130,
        }
        if cfg.line_highlights then
          ext_opts.line_hl_group = change_line_hl
        end
        pcall(vim.api.nvim_buf_set_extmark, target_buf, NS_DIFF, l, 0, ext_opts)

        -- Apply word-level inline highlights on the modified line
        local rel_idx = (l - s_line) + 1
        local wd = paired.new_wd[rel_idx]
        if wd and #wd.new_spans > 0 then
          local buf_line = vim.api.nvim_buf_get_lines(target_buf, l, l + 1, false)[1] or ""
          local blen = #buf_line
          for _, span in ipairs(wd.new_spans) do
            local sc = math.min(span[1], blen)
            local ec = math.min(span[2], blen)
            if ec > sc then
              pcall(vim.api.nvim_buf_set_extmark, target_buf, NS_DIFF, l, sc, {
                end_col = ec,
                hl_group = change_word_hl,
                priority = 140,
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
          local wd = paired.old_wd[i]
          table.insert(virt_lines, build_ghost_line_chunks("  - ", h.old_lines[i], wd and wd.old_spans or nil))
        end
        if #h.old_lines > max_ghost then
          table.insert(virt_lines, {
            { string.format("  … +%d more previous line(s) (press <leader>mdc or <leader>mds)", #h.old_lines - max_ghost), "Comment" },
          })
        end
      end

      local vt = {
        { string.format(" 󰜥 ~%d Modified (-%d/+%d) ", math.max(h.old_count, h.new_count), h.old_count, h.new_count), split_green_mode and "SuperMarkdownDiffBadgeAdd" or "SuperMarkdownDiffBadgeChange" },
      }
      if sem_tag ~= "" then
        table.insert(vt, { sem_tag, sem.hl })
      end
      local header_ext = {
        virt_text = vt,
        virt_text_pos = "eol",
        priority = 135,
      }
      if virt_lines and #virt_lines > 0 then
        header_ext.virt_lines = virt_lines
        header_ext.virt_lines_above = true
      end
      pcall(vim.api.nvim_buf_set_extmark, target_buf, NS_DIFF, s_line, 0, header_ext)
    elseif h.type == "delete" then
      local virt_lines = nil
      if not split_green_mode then
        virt_lines = {}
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
            { string.format("  ▾ %d line(s) deleted here%s (press <leader>mdi to preview)", h.old_count, sem_tag), "SuperMarkdownDiffBadgeDelete" },
          })
        end
      end

      local del_ext = {
        sign_text = "▎-",
        sign_hl_group = "SuperMarkdownDiffSignDelete",
        priority = 135,
      }
      if virt_lines and #virt_lines > 0 then
        del_ext.virt_lines = virt_lines
        del_ext.virt_lines_above = not h.at_eof
      end
      pcall(vim.api.nvim_buf_set_extmark, target_buf, NS_DIFF, s_line, 0, del_ext)
    end
  end
end

--- Mirror active diff extmarks from source_buf into a target buffer (e.g. Live Preview Pane)
--- @param source_buf number
--- @param target_buf number
--- @param line_map? table<number, number> optional mapping from 1-based source_lnum -> 1-based target_lnum
function M.render_into_buf(source_buf, target_buf, line_map)
  if not (source_buf and vim.api.nvim_buf_is_valid(source_buf) and target_buf and vim.api.nvim_buf_is_valid(target_buf)) then
    return
  end
  local st = diff_states[source_buf]
  if not (st and st.enabled) then
    pcall(vim.api.nvim_buf_clear_namespace, target_buf, NS_DIFF, 0, -1)
    return
  end
  local cfg = get_diff_opts()
  local hunks = M.compute_diff(source_buf, st.base_ref)
  local mapped_hunks = hunks
  if type(line_map) == "table" then
    mapped_hunks = {}
    local target_max = vim.api.nvim_buf_line_count(target_buf)
    local function map_lnum(src_l)
      if line_map[src_l] then return line_map[src_l] end
      for d = 1, 5 do
        if line_map[src_l - d] then return line_map[src_l - d] end
        if line_map[src_l + d] then return line_map[src_l + d] end
      end
      return math.min(target_max, math.max(1, src_l))
    end
    for _, h in ipairs(hunks) do
      local copy = vim.deepcopy(h)
      copy.start_line = map_lnum(h.start_line or 1)
      copy.end_line = math.max(copy.start_line, map_lnum(h.end_line or h.start_line or 1))
      table.insert(mapped_hunks, copy)
    end
  end
  local analysis = analyzer.analyze(source_buf)
  local lines = vim.api.nvim_buf_get_lines(source_buf, 0, -1, false)
  local mmd_ranges = get_mermaid_ranges(lines)
  -- Disable byte-offset word_diff on compiled preview buffer where markdown syntax is stripped/transformed
  local target_cfg = vim.deepcopy(cfg)
  if type(line_map) == "table" then
    target_cfg.word_diff = false
  end
  apply_diff_extmarks(source_buf, target_buf, mapped_hunks, target_cfg, st.show_inline_deleted ~= false, analysis, mmd_ranges)
end

local function resolve_source_buf(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then return bufnr end
  -- If invoked from the read-only left base pane of a side-by-side diff, resolve to its source_buf
  for tab, sess in pairs(split_sessions) do
    if sess and sess.base_buf == bufnr and vim.api.nvim_tabpage_is_valid(tab) and sess.source_buf and vim.api.nvim_buf_is_valid(sess.source_buf) then
      return sess.source_buf
    end
  end
  local ok_toc, toc = pcall(require, "super-markdown.toc")
  if ok_toc and type(toc.resolve_markdown_buf) == "function" then
    local resolved = toc.resolve_markdown_buf(bufnr)
    if resolved and vim.api.nvim_buf_is_valid(resolved) then
      return resolved
    end
  end
  return bufnr
end

--- Attach live auto-refresh autocmds for a buffer with diff mode active (debounced on TextChanged)
local function attach_live_refresh(bufnr)
  pcall(vim.api.nvim_clear_autocmds, { group = DIFF_AUGROUP, buffer = bufnr })
  local function do_refresh(ev_name)
    local st = diff_states[bufnr]
    if not (st and st.enabled and vim.api.nvim_buf_is_valid(bufnr)) then return end
    local synced_split = false
    for tab, sess in pairs(split_sessions) do
      if sess and sess.source_buf == bufnr and vim.api.nvim_tabpage_is_valid(tab) then
        if ev_name == "BufWritePost" and type(sess.reload_left_base) == "function" then
          pcall(sess.reload_left_base)
        elseif type(sess.sync_live_edit) == "function" then
          pcall(sess.sync_live_edit)
        end
        synced_split = true
      end
    end
    if not synced_split then
      M.render(bufnr, {
        base_ref = st.base_ref,
        show_inline_deleted = st.show_inline_deleted,
        split_green_mode = st.split_green_mode == true,
      })
    end
  end

  vim.api.nvim_create_autocmd({ "BufWritePost", "InsertLeave" }, {
    group = DIFF_AUGROUP,
    buffer = bufnr,
    callback = function(ev)
      do_refresh(ev and ev.event or "")
    end,
  })

  vim.api.nvim_create_autocmd("TextChanged", {
    group = DIFF_AUGROUP,
    buffer = bufnr,
    callback = function()
      local uv = vim.uv or vim.loop
      if #vim.api.nvim_list_uis() > 0 and uv and uv.new_timer then
        if not live_refresh_timers[bufnr] then
          live_refresh_timers[bufnr] = uv.new_timer()
        end
        live_refresh_timers[bufnr]:stop()
        live_refresh_timers[bufnr]:start(120, 0, vim.schedule_wrap(function()
          do_refresh("TextChanged")
        end))
      else
        do_refresh("TextChanged")
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = DIFF_AUGROUP,
    buffer = bufnr,
    once = true,
    callback = function()
      M.cleanup_buffer(bufnr)
    end,
  })
end

--- Render rich live diff indicators in buffer (tinted lines, word diffs, ghost deleted lines)
--- @param bufnr? number
--- @param opts? table { base_ref?: string, show_inline_deleted?: boolean, split_green_mode?: boolean }
function M.render(bufnr, opts)
  bufnr = resolve_source_buf(bufnr)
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
  local split_green_mode = opts.split_green_mode
  if split_green_mode == nil then
    split_green_mode = prev.split_green_mode == true
  end

  local hunks, stats = M.compute_diff(bufnr, base_ref)
  diff_states[bufnr] = {
    enabled = true,
    base_ref = base_ref,
    show_inline_deleted = show_inline_deleted,
    split_green_mode = split_green_mode == true,
    changed_only = prev.changed_only == true,
    hunks = hunks,
    stats = stats,
  }
  attach_live_refresh(bufnr)

  local analysis = analyzer.analyze(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local mmd_ranges = get_mermaid_ranges(lines)
  apply_diff_extmarks(bufnr, bufnr, hunks, cfg, show_inline_deleted, analysis, mmd_ranges, split_green_mode == true)
  notify_ui_refresh(bufnr)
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
  if live_refresh_timers[bufnr] then
    pcall(function()
      live_refresh_timers[bufnr]:stop()
      live_refresh_timers[bufnr]:close()
    end)
    live_refresh_timers[bufnr] = nil
  end
  pcall(vim.api.nvim_buf_clear_namespace, bufnr, NS_DIFF, 0, -1)
  pcall(vim.api.nvim_clear_autocmds, { group = DIFF_AUGROUP, buffer = bufnr })
  if diff_states[bufnr] then
    diff_states[bufnr].enabled = false
  end
  notify_ui_refresh(bufnr)
end

--- Toggle diff indicators
--- @param bufnr? number
--- @param base_ref? string
--- @return boolean new_state
function M.toggle(bufnr, base_ref)
  bufnr = resolve_source_buf(bufnr)
  local st = diff_states[bufnr]
  if st and st.enabled and not base_ref then
    M.clear(bufnr)
    vim.notify("SuperMarkdown Spec Diff: Disabled 󰄱", vim.log.levels.INFO)
    return false
  else
    if vim.api.nvim_buf_is_valid(bufnr) and not vim.bo[bufnr].modified and vim.api.nvim_buf_get_name(bufnr) ~= "" then
      pcall(vim.cmd, "checktime " .. bufnr)
    end
    M.invalidate_cache(bufnr)
    local target_ref = base_ref or (st and st.base_ref) or get_diff_opts().base_ref
    if not base_ref and (target_ref == "index" or target_ref == ":0") then
      local idx_hunks = M.compute_diff(bufnr, "index")
      if #idx_hunks == 0 then
        local head_hunks = M.compute_diff(bufnr, "HEAD")
        if #head_hunks > 0 then
          target_ref = "HEAD"
        end
      end
    end
    M.render(bufnr, { base_ref = target_ref, split_green_mode = false })
    local s = (diff_states[bufnr] and diff_states[bufnr].stats) or {}
    local ref = (diff_states[bufnr] and diff_states[bufnr].base_ref) or "HEAD"
    vim.notify(
      string.format("SuperMarkdown Spec Diff (%s): Active 󰄵 (+%d ~%d -%d changes)", ref, s.added or 0, s.modified or 0, s.deleted or 0),
      vim.log.levels.INFO
    )
    return true
  end
end

--- Toggle inline ghost deleted/old lines in the active diff view.
--- If diff mode is not yet enabled on the buffer, enables it immediately with inline ghost lines SHOWN.
--- @param bufnr? number
--- @return boolean new_show_state
function M.toggle_inline_deleted(bufnr)
  bufnr = resolve_source_buf(bufnr)
  if vim.api.nvim_buf_is_valid(bufnr) and not vim.bo[bufnr].modified and vim.api.nvim_buf_get_name(bufnr) ~= "" then
    pcall(vim.cmd, "checktime " .. bufnr)
  end
  M.invalidate_cache(bufnr)

  local st = diff_states[bufnr]
  local next_val
  if not (st and st.enabled) then
    -- First press when diff is off: turn diff ON and SHOW inline previous/deleted lines immediately
    next_val = true
  else
    local cur = st.show_inline_deleted
    if cur == nil then
      cur = get_diff_opts().show_inline_deleted
    end
    next_val = not cur
  end

  local target_ref = (st and st.base_ref) or get_diff_opts().base_ref
  if target_ref == "index" or target_ref == ":0" then
    local idx_hunks = M.compute_diff(bufnr, "index")
    if #idx_hunks == 0 then
      local head_hunks = M.compute_diff(bufnr, "HEAD")
      if #head_hunks > 0 then
        target_ref = "HEAD"
      end
    end
  end

  M.render(bufnr, { base_ref = target_ref, show_inline_deleted = next_val, split_green_mode = false })
  local s = (diff_states[bufnr] and diff_states[bufnr].stats) or {}
  local ref = (diff_states[bufnr] and diff_states[bufnr].base_ref) or target_ref
  vim.notify(
    string.format(
      "SuperMarkdown Diff Inline Previous Lines (%s · +%d ~%d -%d): %s",
      ref,
      s.added or 0,
      s.modified or 0,
      s.deleted or 0,
      next_val and "Shown 󰄵" or "Hidden 󰄱"
    ),
    vim.log.levels.INFO
  )
  return next_val
end

--- Jump to next changed block
--- @param bufnr? number
function M.jump_next(bufnr)
  local cur_tab = vim.api.nvim_get_current_tabpage()
  local active_sess = split_sessions[cur_tab]
  if active_sess and type(active_sess.jump_diff_split) == "function" then
    active_sess.jump_diff_split(1)
    return
  end

  bufnr = resolve_source_buf(bufnr)
  local hunks, _ = M.compute_diff(bufnr)
  if #hunks == 0 then
    vim.notify("SuperMarkdown: No changes detected against " .. M.get_base_mode(bufnr), vim.log.levels.INFO)
    return
  end

  local cur_line = vim.api.nvim_win_get_cursor(0)[1]
  for idx, h in ipairs(hunks) do
    if h.start_line > cur_line then
      vim.api.nvim_win_set_cursor(0, { h.start_line, 0 })
      vim.cmd("normal! zvzz")
      vim.notify(string.format("SuperMarkdown Diff: Hunk %d/%d (L%d) · <leader>mda stage/accept · <leader>mdx revert", idx, #hunks, h.start_line), vim.log.levels.INFO)
      return
    end
  end

  vim.api.nvim_win_set_cursor(0, { hunks[1].start_line, 0 })
  vim.cmd("normal! zvzz")
  vim.notify(string.format("SuperMarkdown Diff: Hunk 1/%d (L%d) [wrapped]", #hunks, hunks[1].start_line), vim.log.levels.INFO)
end

--- Jump to previous changed block
--- @param bufnr? number
function M.jump_prev(bufnr)
  local cur_tab = vim.api.nvim_get_current_tabpage()
  local active_sess = split_sessions[cur_tab]
  if active_sess and type(active_sess.jump_diff_split) == "function" then
    active_sess.jump_diff_split(-1)
    return
  end

  bufnr = resolve_source_buf(bufnr)
  local hunks, _ = M.compute_diff(bufnr)
  if #hunks == 0 then
    vim.notify("SuperMarkdown: No changes detected against " .. M.get_base_mode(bufnr), vim.log.levels.INFO)
    return
  end

  local cur_line = vim.api.nvim_win_get_cursor(0)[1]
  for i = #hunks, 1, -1 do
    local h = hunks[i]
    if h.start_line < cur_line then
      vim.api.nvim_win_set_cursor(0, { h.start_line, 0 })
      vim.cmd("normal! zvzz")
      vim.notify(string.format("SuperMarkdown Diff: Hunk %d/%d (L%d) · <leader>mda stage/accept · <leader>mdx revert", i, #hunks, h.start_line), vim.log.levels.INFO)
      return
    end
  end

  local last = hunks[#hunks]
  vim.api.nvim_win_set_cursor(0, { last.start_line, 0 })
  vim.cmd("normal! zvzz")
  vim.notify(string.format("SuperMarkdown Diff: Hunk %d/%d (L%d) [wrapped]", #hunks, #hunks, last.start_line), vim.log.levels.INFO)
end

--- Refresh any open side-by-side diff splits tracking `bufnr` so left base & split colors stay in sync
--- @param bufnr number
--- @return boolean refreshed
local function refresh_active_diff_splits(bufnr)
  local refreshed = false
  for tab, sess in pairs(split_sessions) do
    if sess and sess.source_buf == bufnr and vim.api.nvim_tabpage_is_valid(tab) and type(sess.reload_left_base) == "function" then
      pcall(sess.reload_left_base)
      refreshed = true
    end
  end
  return refreshed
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

  -- Restore/remove temporary split keymaps (`q`, `Q`, `<Esc>`, `<C-j>`, `<C-k>`, `<C-n>`, `<C-p>`) on source_buf if no other diff split uses it
  if sess.source_buf and vim.api.nvim_buf_is_valid(sess.source_buf) then
    local still_used = false
    for _, other in pairs(split_sessions) do
      if other and other.source_buf == sess.source_buf then
        still_used = true
        break
      end
    end
    if not still_used then
      local saved = sess.prev_source_keys or {}
      for _, key in ipairs({ "q", "Q", "<Esc>", "<C-j>", "<C-k>", "<C-n>", "<C-p>" }) do
        pcall(vim.keymap.del, "n", key, { buffer = sess.source_buf })
        local prev_m = saved[key]
        if prev_m and (prev_m.callback or prev_m.rhs) then
          pcall(vim.keymap.set, "n", key, prev_m.callback or prev_m.rhs, {
            buffer = sess.source_buf,
            silent = prev_m.silent == 1,
            noremap = prev_m.noremap == 1,
            nowait = prev_m.nowait == 1,
            expr = prev_m.expr == 1,
            desc = prev_m.desc,
          })
        end
      end
    end
  end

  -- Close the diff tab if we created a dedicated tab, else just close base_win
  if vim.api.nvim_tabpage_is_valid(tabpage) and #vim.api.nvim_list_tabpages() > 1 then
    local tabnr = vim.api.nvim_tabpage_get_number(tabpage)
    pcall(vim.cmd, tostring(tabnr) .. "tabclose")
  elseif sess.base_win and vim.api.nvim_win_is_valid(sess.base_win) then
    pcall(vim.api.nvim_win_close, sess.base_win, true)
  end

  if sess.base_buf and vim.api.nvim_buf_is_valid(sess.base_buf) then
    pcall(vim.api.nvim_buf_delete, sess.base_buf, { force = true })
  end

  if sess.prev_tab and vim.api.nvim_tabpage_is_valid(sess.prev_tab) then
    pcall(vim.api.nvim_set_current_tabpage, sess.prev_tab)
  end

  -- Restore previous diff overlay state on source_buf after closing split diff
  if sess.source_buf and vim.api.nvim_buf_is_valid(sess.source_buf) then
    if sess.prev_diff_enabled then
      pcall(M.render, sess.source_buf, {
        base_ref = sess.prev_diff_base,
        show_inline_deleted = sess.prev_show_inline,
        split_green_mode = false,
      })
    else
      pcall(M.clear, sess.source_buf)
      if diff_states[sess.source_buf] then
        diff_states[sess.source_buf].base_ref = sess.prev_diff_base
        diff_states[sess.source_buf].split_green_mode = false
      end
    end
  end

  return true
end

--- Open a native rendered side-by-side diff tab (Left: git base ref, Right: live editable spec)
--- Both panes are rendered with super-markdown and synced via Neovim's native diffthis.
--- @param bufnr? number
--- @param base_ref? string
--- @return table|nil session
function M.open_diff_split(bufnr, base_ref)
  -- If already inside a diff split tab, toggle it closed
  local cur_tab = vim.api.nvim_get_current_tabpage()
  if split_sessions[cur_tab] then
    M.close_diff_split(cur_tab)
    return nil
  end

  bufnr = resolve_source_buf(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then return nil end

  -- Reload external disk edits (e.g. from an AI agent) if the buffer has no unsaved edits
  if not vim.bo[bufnr].modified and vim.api.nvim_buf_get_name(bufnr) ~= "" then
    pcall(vim.cmd, "checktime " .. bufnr)
  end

  base_ref = base_ref or (diff_states[bufnr] and diff_states[bufnr].base_ref) or get_diff_opts().base_ref
  M.invalidate_cache(bufnr)
  local old_lines, source_label = M.get_base_lines(bufnr, base_ref)
  if not old_lines then
    vim.notify("SuperMarkdown: Could not load base version (" .. base_ref .. ") for side-by-side diff", vim.log.levels.WARN)
    return nil
  end

  local hunks, stats = M.compute_diff(bufnr, base_ref)
  -- If diffing against git index shows 0 unstaged hunks, check if there are staged changes vs HEAD
  if #hunks == 0 and (base_ref == "index" or base_ref == ":0") then
    local head_hunks, head_stats = M.compute_diff(bufnr, "HEAD")
    if #head_hunks > 0 then
      base_ref = "HEAD"
      old_lines, source_label = M.get_base_lines(bufnr, "HEAD")
      hunks, stats = head_hunks, head_stats
    end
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

  -- Enable Neovim native diff mode on both panes with clean diff foldtext & winbars
  -- Place `%<` after the primary badge so BASE/WORKING label & hunk counts are NEVER truncated on narrow splits.
  local function format_winbars(lbl, cur_hunks, cur_stats)
    local left_wb = string.format(
      " %%#SuperMarkdownDiffBadgeDelete# 󰜥 BASE: %s (%s) %%* %%< [A] accept · [X] revert · [u] unstage · [b] base · [q] close ",
      lbl,
      file_name
    )
    local delta_str = (#cur_hunks > 0)
      and string.format("+%d ~%d -%d (%d)", cur_stats.added or 0, cur_stats.modified or 0, cur_stats.deleted or 0, #cur_hunks)
      or "Clean"
    local right_wb = string.format(
      " %%#SuperMarkdownDiffBadgeAdd# 󰈚 WORKING: %s · %s %%* %%< [<C-j>/<C-k>] jump · [<leader>mda] accept · [<leader>mdx] revert · [q] close ",
      file_name,
      delta_str
    )
    pcall(vim.api.nvim_set_option_value, "winbar", left_wb, { win = left_win })
    pcall(vim.api.nvim_set_option_value, "winbar", right_wb, { win = right_win })
  end

  local prev_diff_st = diff_states[bufnr] and vim.deepcopy(diff_states[bufnr]) or nil

  vim.api.nvim_win_call(left_win, function()
    vim.cmd("diffthis")
    pcall(vim.api.nvim_set_option_value, "wrap", true, { win = left_win })
    pcall(vim.api.nvim_set_option_value, "foldtext", "foldtext()", { win = left_win })
    pcall(
      vim.api.nvim_set_option_value,
      "winhighlight",
      "DiffAdd:SuperMarkdownDiffSplitDelLine,DiffChange:SuperMarkdownDiffSplitDelLine,DiffText:SuperMarkdownDiffSplitDelWord,DiffDelete:SuperMarkdownDiffSplitFiller",
      { win = left_win }
    )
  end)
  vim.api.nvim_win_call(right_win, function()
    vim.cmd("diffthis")
    pcall(vim.api.nvim_set_option_value, "wrap", true, { win = right_win })
    pcall(vim.api.nvim_set_option_value, "foldtext", "foldtext()", { win = right_win })
    pcall(
      vim.api.nvim_set_option_value,
      "winhighlight",
      "DiffAdd:SuperMarkdownDiffSplitAddLine,DiffChange:SuperMarkdownDiffSplitAddLine,DiffText:SuperMarkdownDiffSplitAddWord,DiffDelete:SuperMarkdownDiffSplitDelLine",
      { win = right_win }
    )
  end)
  format_winbars(source_label, hunks, stats)

  -- Paint unmistakable Red backgrounds on deleted/old lines in the left pane and Green backgrounds
  -- on added/new lines in the right pane (at priority 130 so they stay visible on headings & codeblocks)
  apply_base_split_extmarks(base_buf, hunks, get_diff_opts())
  pcall(M.render, bufnr, { base_ref = base_ref, show_inline_deleted = false, split_green_mode = true })

  -- Focus the editable right pane and jump straight to the first changed hunk so diff is immediately visible
  vim.api.nvim_set_current_win(right_win)
  if #hunks > 0 and hunks[1].start_line then
    local total = vim.api.nvim_buf_line_count(bufnr)
    local target_line = math.max(1, math.min(total, hunks[1].start_line))
    pcall(vim.api.nvim_win_set_cursor, right_win, { target_line, 0 })
    pcall(vim.cmd, "normal! zvzz")
    pcall(vim.cmd, "diffupdate")
  end

  local prev_source_keys = {}
  pcall(function()
    vim.api.nvim_buf_call(bufnr, function()
      for _, key in ipairs({ "q", "Q", "<Esc>", "<C-j>", "<C-k>", "<C-n>", "<C-p>" }) do
        local m = vim.fn.maparg(key, "n", false, true)
        if type(m) == "table" and m.buffer == 1 and (m.rhs or m.callback) then
          prev_source_keys[key] = m
        end
      end
    end)
  end)

  local sess = {
    tab = diff_tab,
    prev_tab = prev_tab,
    source_buf = bufnr,
    source_win = right_win,
    base_buf = base_buf,
    base_win = left_win,
    base_ref = base_ref,
    prev_source_keys = prev_source_keys,
    prev_diff_enabled = prev_diff_st and prev_diff_st.enabled == true or false,
    prev_diff_base = prev_diff_st and prev_diff_st.base_ref or nil,
    prev_show_inline = prev_diff_st and prev_diff_st.show_inline_deleted or nil,
  }
  split_sessions[diff_tab] = sess

  local function jump_diff_split(dir)
    local active_ref = (diff_states[bufnr] and diff_states[bufnr].base_ref) or base_ref
    local cur_hunks = M.compute_diff(bufnr, active_ref)
    if not cur_hunks or #cur_hunks == 0 then
      vim.notify("SuperMarkdown: No changes detected against " .. active_ref, vim.log.levels.INFO)
      return
    end

    local cur_win = vim.api.nvim_get_current_win()
    local on_left = (cur_win == left_win)
    local cur_line = vim.api.nvim_win_get_cursor(cur_win)[1]
    local target_idx = nil
    local wrapped = false

    local function hunk_anchor(h)
      if on_left then
        return math.max(1, h.old_start or 1)
      end
      return math.max(1, h.start_line or 1)
    end

    if dir > 0 then
      for idx, h in ipairs(cur_hunks) do
        if hunk_anchor(h) > cur_line then
          target_idx = idx
          break
        end
      end
      if not target_idx then
        target_idx = 1
        wrapped = true
      end
    else
      for idx = #cur_hunks, 1, -1 do
        if hunk_anchor(cur_hunks[idx]) < cur_line then
          target_idx = idx
          break
        end
      end
      if not target_idx then
        target_idx = #cur_hunks
        wrapped = true
      end
    end

    local h = cur_hunks[target_idx]
    if right_win and vim.api.nvim_win_is_valid(right_win) and vim.api.nvim_buf_is_valid(bufnr) then
      local r_total = math.max(1, vim.api.nvim_buf_line_count(bufnr))
      local r_line = math.max(1, math.min(r_total, h.start_line or 1))
      pcall(vim.api.nvim_win_set_cursor, right_win, { r_line, 0 })
    end
    if left_win and vim.api.nvim_win_is_valid(left_win) and vim.api.nvim_buf_is_valid(base_buf) then
      local l_total = math.max(1, vim.api.nvim_buf_line_count(base_buf))
      local l_line = math.max(1, math.min(l_total, h.old_start or 1))
      pcall(vim.api.nvim_win_set_cursor, left_win, { l_line, 0 })
    end
    pcall(vim.cmd, "normal! zvzz")
    pcall(vim.cmd, "syncbind")
    vim.notify(
      string.format(
        "SuperMarkdown Diff: Hunk %d/%d (L%d)%s · <C-j>/<C-k> jump",
        target_idx,
        #cur_hunks,
        h.start_line or 1,
        wrapped and " [wrapped]" or ""
      ),
      vim.log.levels.INFO
    )
  end
  sess.jump_diff_split = jump_diff_split

  -- Allow pressing `q`, `Q`, or `<Esc>` in Normal mode from the right working pane to quit back from the split diff
  for _, close_key in ipairs({ "q", "Q", "<Esc>" }) do
    vim.keymap.set("n", close_key, function()
      local cur_t = vim.api.nvim_get_current_tabpage()
      if split_sessions[cur_t] then
        M.close_diff_split(cur_t)
      else
        local raw = vim.api.nvim_replace_termcodes(close_key, true, false, true)
        vim.api.nvim_feedkeys(raw, "n", false)
      end
    end, { buffer = bufnr, silent = true, nowait = true, desc = "SuperMarkdown: Quit Side-by-Side Diff Split" })
  end

  -- Allow pressing `<C-j>`/`<C-n>` (next change) and `<C-k>`/`<C-p>` (prev change) from the right working pane
  for _, nav in ipairs({
    { key = "<C-j>", dir = 1, desc = "Next Diff Hunk" },
    { key = "<C-k>", dir = -1, desc = "Previous Diff Hunk" },
    { key = "<C-n>", dir = 1, desc = "Next Diff Hunk" },
    { key = "<C-p>", dir = -1, desc = "Previous Diff Hunk" },
  }) do
    vim.keymap.set("n", nav.key, function()
      local cur_t = vim.api.nvim_get_current_tabpage()
      if split_sessions[cur_t] then
        jump_diff_split(nav.dir)
      else
        local raw = vim.api.nvim_replace_termcodes(nav.key, true, false, true)
        vim.api.nvim_feedkeys(raw, "n", false)
      end
    end, { buffer = bufnr, silent = true, nowait = true, desc = "SuperMarkdown: " .. nav.desc })
  end

  -- Clean up temporary keymap if user closes the diff tab via :tabclose
  local close_aug = vim.api.nvim_create_augroup("SuperMarkdownDiffSplit_" .. diff_tab, { clear = true })
  vim.api.nvim_create_autocmd("TabClosed", {
    group = close_aug,
    callback = function()
      if split_sessions[diff_tab] and not vim.api.nvim_tabpage_is_valid(diff_tab) then
        M.close_diff_split(diff_tab)
        pcall(vim.api.nvim_del_augroup_by_id, close_aug)
      end
    end,
  })

  -- Convenient review, staging & close keymaps on the read-only left pane
  local review = require("super-markdown.spec.review")
  local left_opts = { buffer = base_buf, silent = true, nowait = true }
  local current_source_label = source_label
  local function sync_live_edit()
    local active_ref = (diff_states[bufnr] and diff_states[bufnr].base_ref) or base_ref
    diff_compute_cache[bufnr] = nil
    local cur_hunks, cur_stats = M.compute_diff(bufnr, active_ref)
    if vim.api.nvim_buf_is_valid(base_buf) then
      apply_base_split_extmarks(base_buf, cur_hunks, get_diff_opts())
    end
    pcall(M.render, bufnr, { base_ref = active_ref, show_inline_deleted = false, split_green_mode = true })
    format_winbars(current_source_label or active_ref, cur_hunks, cur_stats)
    pcall(vim.cmd, "diffupdate")
  end
  local function reload_left_base()
    local active_ref = (diff_states[bufnr] and diff_states[bufnr].base_ref) or base_ref
    M.invalidate_cache(bufnr)
    local updated_old, updated_lbl = M.get_base_lines(bufnr, active_ref)
    updated_old = updated_old or {}
    current_source_label = updated_lbl or active_ref
    local cur_hunks, cur_stats = M.compute_diff(bufnr, active_ref)
    if vim.api.nvim_buf_is_valid(base_buf) then
      vim.bo[base_buf].modifiable = true
      vim.bo[base_buf].readonly = false
      vim.api.nvim_buf_set_lines(base_buf, 0, -1, false, updated_old)
      vim.bo[base_buf].modifiable = false
      vim.bo[base_buf].readonly = true
      pcall(function() require("super-markdown.render").render(base_buf) end)
      apply_base_split_extmarks(base_buf, cur_hunks, get_diff_opts())
      pcall(M.render, bufnr, { base_ref = active_ref, show_inline_deleted = false, split_green_mode = true })
      format_winbars(current_source_label, cur_hunks, cur_stats)
      pcall(vim.cmd, "diffupdate")
    end
  end
  sess.sync_live_edit = sync_live_edit
  sess.reload_left_base = reload_left_base
  local km = (config.options and config.options.keymaps) or {}
  -- Resolve the target working line corresponding to the cursor in left_win (important for deleted hunks!)
  local function resolve_left_target_line()
    local l_line = vim.api.nvim_win_get_cursor(left_win)[1]
    local active_ref = (diff_states[bufnr] and diff_states[bufnr].base_ref) or base_ref
    local cur_hunks = M.compute_diff(bufnr, active_ref)
    for _, h in ipairs(cur_hunks or {}) do
      local os = h.old_start or 1
      local oe = os + math.max(1, h.old_count or 1) - 1
      if l_line >= os and l_line <= oe then
        return h.start_line or 1
      end
    end
    return vim.api.nvim_win_get_cursor(right_win)[1]
  end
  local function left_accept_hunk()
    local line = resolve_left_target_line()
    if M.accept_hunk_at_cursor(bufnr, line, { no_advance = true }) then
      if get_diff_opts().auto_advance_on_triage then
        local active_ref = (diff_states[bufnr] and diff_states[bufnr].base_ref) or base_ref
        local rem = M.compute_diff(bufnr, active_ref)
        if #rem > 0 then
          jump_diff_split(1)
        end
      end
    end
  end
  local function left_revert_hunk()
    local line = resolve_left_target_line()
    M.revert_hunk_at_cursor(bufnr, line, { no_advance = true })
  end
  local function left_unstage_hunk()
    local line = resolve_left_target_line()
    M.unstage_hunk_at_cursor(bufnr, line)
  end

  vim.keymap.set("n", "q", function() M.close_diff_split(diff_tab) end, left_opts)
  vim.keymap.set("n", "Q", function() M.close_diff_split(diff_tab) end, left_opts)
  vim.keymap.set("n", "<Esc>", function() M.close_diff_split(diff_tab) end, left_opts)
  vim.keymap.set("n", "<C-j>", function() jump_diff_split(1) end, left_opts)
  vim.keymap.set("n", "<C-k>", function() jump_diff_split(-1) end, left_opts)
  vim.keymap.set("n", "<C-n>", function() jump_diff_split(1) end, left_opts)
  vim.keymap.set("n", "<C-p>", function() jump_diff_split(-1) end, left_opts)
  vim.keymap.set("n", "a", function()
    local line = vim.api.nvim_win_get_cursor(right_win)[1]
    review.review_approve(bufnr, line)
    reload_left_base()
  end, left_opts)
  vim.keymap.set("n", "A", left_accept_hunk, left_opts)
  vim.keymap.set("n", "u", left_unstage_hunk, left_opts)
  vim.keymap.set("n", "X", left_revert_hunk, left_opts)
  if km.hunk_accept and km.hunk_accept ~= "" then
    vim.keymap.set("n", km.hunk_accept, left_accept_hunk, left_opts)
  end
  if km.hunk_unstage and km.hunk_unstage ~= "" then
    vim.keymap.set("n", km.hunk_unstage, left_unstage_hunk, left_opts)
  end
  if km.hunk_revert and km.hunk_revert ~= "" then
    vim.keymap.set("n", km.hunk_revert, left_revert_hunk, left_opts)
  end
  if km.section_accept and km.section_accept ~= "" then
    vim.keymap.set("n", km.section_accept, function()
      local line = vim.api.nvim_win_get_cursor(right_win)[1]
      M.accept_section_at_cursor(bufnr, line)
    end, left_opts)
  end
  if km.section_revert and km.section_revert ~= "" then
    vim.keymap.set("n", km.section_revert, function()
      local line = vim.api.nvim_win_get_cursor(right_win)[1]
      M.revert_section_at_cursor(bufnr, line)
    end, left_opts)
  end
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
  vim.keymap.set("n", "b", function()
    M.pick_base_ref(bufnr, function()
      reload_left_base()
    end)
  end, left_opts)
  vim.keymap.set("n", "e", function()
    review.review_export(bufnr)
  end, left_opts)

  if #hunks == 0 then
    vim.notify(
      string.format("SuperMarkdown Side-by-Side Diff (%s ↔ Working): No differences · Press 'b' in left pane to pick another branch/base, or 'q'/'<Esc>' to close", source_label),
      vim.log.levels.INFO
    )
  else
    vim.notify(
      string.format(
        "SuperMarkdown Side-by-Side Diff (%s ↔ Working · %d hunk(s): +%d ~%d -%d) · <C-j>/<C-k> or ]c/[c to jump · 'q'/'<Esc>' to close",
        source_label,
        #hunks,
        stats.added or 0,
        stats.modified or 0,
        stats.deleted or 0
      ),
      vim.log.levels.INFO
    )
  end
  return sess
end

--- Open Agent Change Eyeballer Dashboard (with semantic tags, git staging, before/after lines & 1-key review)
--- @param bufnr? number
--- @param base_ref? string
--- @param opts? table { filter_high_signal?: boolean }
function M.open_diff_dashboard(bufnr, base_ref, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}
  base_ref = base_ref or (diff_states[bufnr] and diff_states[bufnr].base_ref) or get_diff_opts().base_ref
  local filter_high = opts.filter_high_signal == true
  local hunks, stats = M.compute_diff(bufnr, base_ref)
  local analysis = analyzer.analyze(bufnr)
  local sec_diffs = M.get_section_diffs(bufnr, base_ref)
  local sec_changes = M.get_section_changes(bufnr, base_ref)
  local staged = M.get_staged_summary(bufnr)
  local cur_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local mmd_ranges = get_mermaid_ranges(cur_lines)

  -- Classify all hunks and aggregate semantic impact counts
  local sem_counts = { STALE = 0, REQ = 0, RISK = 0, DIAGRAM = 0, TABLE = 0, TASK = 0, PROSE = 0 }
  local hunk_sems = {}
  for idx, h in ipairs(hunks) do
    local sem = M.classify_hunk(h, analysis, mmd_ranges)
    hunk_sems[idx] = sem
    sem_counts[sem.category] = (sem_counts[sem.category] or 0) + 1
  end

  if dash_win and vim.api.nvim_win_is_valid(dash_win) then
    pcall(vim.api.nvim_win_close, dash_win, true)
  end

  dash_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[dash_buf].bufhidden = "wipe"
  vim.bo[dash_buf].filetype = "supermarkdown_diff"

  local base_display = (base_ref == "index") and "git:index (Unreviewed Queue)" or base_ref
  local lines = {
    " 󰜥 SuperMarkdown: Agent Spec Changes & Review HUD",
    "──────────────────────────────────────────────────────────────────────────────────────",
    string.format(" 󰈙 Document: %s   │   Base: %s%s", vim.fs.basename(analysis.filename or "SPEC.md"), base_display, filter_high and "   [HIGH-SIGNAL ONLY]" or ""),
    string.format(" 󰮍 Unreviewed vs %s: +%d Added  ·  ~%d Modified  ·  -%d Deleted  (%d hunks)", base_ref, stats.added, stats.modified, stats.deleted, #hunks),
  }

  if staged and (staged.hunk_count > 0 or base_ref == "index") then
    table.insert(lines, string.format(
      " 󰄵 Staged in Git (vs HEAD): +%d Added  ·  ~%d Modified  ·  -%d Deleted  (%d staged hunk%s)",
      staged.added, staged.modified, staged.deleted, staged.hunk_count, staged.hunk_count == 1 and "" or "s"
    ))
  end

  local impact_parts = {}
  if sem_counts.STALE > 0 then table.insert(impact_parts, string.format("󰀦 %d STALE APPROVAL", sem_counts.STALE)) end
  if sem_counts.REQ > 0 then table.insert(impact_parts, string.format("󰅒 %d REQ/SPEC", sem_counts.REQ)) end
  if sem_counts.RISK > 0 then table.insert(impact_parts, string.format("󰌾 %d RISK/SEC", sem_counts.RISK)) end
  if sem_counts.DIAGRAM > 0 then table.insert(impact_parts, string.format("󰡷 %d DIAGRAM", sem_counts.DIAGRAM)) end
  if sem_counts.TABLE > 0 then table.insert(impact_parts, string.format("󰓫 %d TABLE", sem_counts.TABLE)) end
  if sem_counts.TASK > 0 then table.insert(impact_parts, string.format("󰄵 %d TASK", sem_counts.TASK)) end
  if #sec_changes.added_sections > 0 then table.insert(impact_parts, string.format("+%d New Sec", #sec_changes.added_sections)) end
  if #sec_changes.deleted_sections > 0 then table.insert(impact_parts, string.format("-%d Deleted Sec", #sec_changes.deleted_sections)) end
  if #impact_parts > 0 then
    table.insert(lines, " 󰀦 Semantic Impact: " .. table.concat(impact_parts, "  ·  "))
  end

  table.insert(lines, "──────────────────────────────────────────────────────────────────────────────────────")
  table.insert(lines, "")
  table.insert(lines, " ## Sections Touched by Changes:")

  local target_lines = {}
  local target_hunks = {}
  local touched_count = 0
  for _, s in ipairs(analysis.sections or {}) do
    local sd = sec_diffs[s.lnum]
    if (sd and (sd.added > 0 or sd.modified > 0 or sd.deleted > 0)) or s.approval_stale then
      touched_count = touched_count + 1
      local item_line = #lines + 1
      target_lines[item_line] = s.lnum
      local stale_flag = s.approval_stale and "  [󰀦 STALE APPROVAL]" or ""
      table.insert(lines, string.format(
        "   ▶ %s%s  [+%d ~%d -%d]%s (Line %d)",
        string.rep("  ", math.max(0, s.level - 1)), s.title,
        sd and sd.added or 0, sd and sd.modified or 0, sd and sd.deleted or 0, stale_flag, s.lnum
      ))
    end
  end
  for _, ds in ipairs(sec_changes.deleted_sections or {}) do
    touched_count = touched_count + 1
    table.insert(lines, string.format("   ✖ [DELETED SECTION] %s%s (was Line %d)", string.rep("  ", math.max(0, ds.level - 1)), ds.title, ds.lnum))
  end
  if touched_count == 0 then
    table.insert(lines, string.format("   (No sections modified — spec is in sync with %s)", base_ref))
  end

  table.insert(lines, "")
  table.insert(lines, " ## Detailed Change Hunks (press <CR> jump, A stage/accept, X revert, a approve, b base):")

  local MAX_HUD_LINES = 600
  local truncated_hunks = 0
  if #hunks == 0 then
    table.insert(lines, "   (Clean — no unreviewed changes against " .. base_ref .. ")")
  else
    for idx, h in ipairs(hunks) do
      local sem = hunk_sems[idx]
      local is_high = (sem.category == "STALE" or sem.category == "REQ" or sem.category == "RISK" or sem.category == "DIAGRAM")
      if (not filter_high) or is_high then
        if #lines >= MAX_HUD_LINES then
          truncated_hunks = truncated_hunks + 1
        else
          local type_icon = (h.type == "add") and "󰐕 Added" or ((h.type == "change") and "󰜥 Modified" or "󰍴 Deleted")
          local sem_str = (sem.category ~= "PROSE") and string.format("  [%s %s]", sem.icon, sem.label) or ""
          local h_header = string.format("   [%d] %s at Line %d (new:%d, old:%d)%s", idx, type_icon, h.start_line, h.new_count, h.old_count, sem_str)
          local item_line = #lines + 1
          target_lines[item_line] = h.start_line
          target_hunks[item_line] = h
          table.insert(lines, h_header)

          -- Show removed/old lines first (-)
          for _, ol in ipairs(h.old_lines or {}) do
            if #lines < MAX_HUD_LINES then
              local lnum_idx = #lines + 1
              target_lines[lnum_idx] = h.start_line
              target_hunks[lnum_idx] = h
              table.insert(lines, "       - " .. ol:sub(1, 108))
            end
          end
          -- Show added/new lines (+)
          for _, nl in ipairs(h.new_lines or {}) do
            if #lines < MAX_HUD_LINES then
              local lnum_idx = #lines + 1
              target_lines[lnum_idx] = h.start_line
              target_hunks[lnum_idx] = h
              table.insert(lines, "       + " .. nl:sub(1, 108))
            end
          end
        end
      end
    end
    if truncated_hunks > 0 then
      table.insert(lines, string.format("   … +%d more hunk(s) not shown (press [f] for high-signal only or [s] for Side-by-Side)", truncated_hunks))
    end
  end

  table.insert(lines, "")
  table.insert(lines, "──────────────────────────────────────────────────────────────────────────────────────")
  table.insert(lines, " [<CR>]: Jump · [A]: Stage/Accept · [X]: Revert · [u]: Unstage · [a]: Approve · [x]: Reject · [?]: @agent")
  table.insert(lines, " [b]: Base Picker · [f]: High-Signal Filter · [s]: Side-by-Side · [e]: Export · [r]: Refresh · [q]: Close")

  vim.bo[dash_buf].modifiable = true
  vim.api.nvim_buf_set_lines(dash_buf, 0, -1, false, lines)
  vim.bo[dash_buf].modifiable = false

  local width = math.min(124, math.floor(vim.o.columns * 0.92))
  local height = math.min(#lines + 2, math.floor(vim.o.lines * 0.86))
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
  hl_pattern(2, "%[HIGH%-SIGNAL ONLY%]", "SuperMarkdownReviewRejected")
  hl_pattern(2, "│", "SuperMarkdownDivider")

  for i, line in ipairs(lines) do
    local l_idx = i - 1
    if line:find("^ 󰮍") or line:find("^ 󰄵 Staged") then
      hl_pattern(l_idx, "%+%d+%s+Added", "SuperMarkdownReviewDiffAdd")
      hl_pattern(l_idx, "~%d+%s+Modified", "SuperMarkdownReviewDiffMod")
      hl_pattern(l_idx, "%-%d+%s+Deleted", "SuperMarkdownReviewDiffDel")
      hl_pattern(l_idx, "·", "SuperMarkdownDivider")
    elseif line:find("^ 󰀦 Semantic Impact:") then
      hl_pattern(l_idx, "󰀦%s+%d+%s+STALE APPROVAL", "SuperMarkdownReviewRejected")
      hl_pattern(l_idx, "󰅒%s+%d+%s+REQ/SPEC", "SuperMarkdownSpecReqId")
      hl_pattern(l_idx, "󰌾%s+%d+%s+RISK/SEC", "SuperMarkdownRiskHigh")
      hl_pattern(l_idx, "󰡷%s+%d+%s+DIAGRAM", "SuperMarkdownSpecBadgeImpl")
      hl_pattern(l_idx, "%+%d+%s+New Sec", "SuperMarkdownReviewDiffAdd")
      hl_pattern(l_idx, "%-%d+%s+Deleted Sec", "SuperMarkdownReviewDiffDel")
      hl_pattern(l_idx, "·", "SuperMarkdownDivider")
    elseif line:find("^───") then
      add_hl(l_idx, 0, -1, "SuperMarkdownDivider")
    elseif line:find("^%s*## Sections Touched") or line:find("^%s*## Detailed Change Hunks") then
      add_hl(l_idx, 0, -1, "SuperMarkdownH2")
    elseif line:find("^%s*✖ %[DELETED SECTION%]") then
      add_hl(l_idx, 0, -1, "SuperMarkdownReviewDiffDel")
    elseif line:find("^%s*▶") then
      hl_pattern(l_idx, "▶", "SuperMarkdownReviewKeyNav")
      hl_pattern(l_idx, "%+%d+", "SuperMarkdownReviewDiffAdd")
      hl_pattern(l_idx, "~%d+", "SuperMarkdownReviewDiffMod")
      hl_pattern(l_idx, "%-%d+", "SuperMarkdownReviewDiffDel")
      hl_pattern(l_idx, "%[󰀦 STALE APPROVAL%]", "SuperMarkdownReviewRejected")
      hl_pattern(l_idx, "%(Line %d+%)", "Comment")
    elseif line:find("^%s*%[%d+%]%s+󰐕%s+Added") then
      hl_pattern(l_idx, "%[%d+%]", "SuperMarkdownReviewKeyNav")
      hl_pattern(l_idx, "󰐕%s+Added", "SuperMarkdownReviewDiffAdd")
      hl_pattern(l_idx, "at Line %d+", "SuperMarkdownInlineCode")
      hl_pattern(l_idx, "%(new:%d+, old:%d+%)", "Comment")
      hl_pattern(l_idx, "%[󰀦 STALE APPROVAL%]", "SuperMarkdownReviewRejected")
      hl_pattern(l_idx, "%[󰅒 REQ/SPEC%]", "SuperMarkdownSpecReqId")
      hl_pattern(l_idx, "%[󰌾 RISK/SEC%]", "SuperMarkdownRiskHigh")
      hl_pattern(l_idx, "%[󰡷 DIAGRAM%]", "SuperMarkdownSpecBadgeImpl")
    elseif line:find("^%s*%[%d+%]%s+󰜥%s+Modified") then
      hl_pattern(l_idx, "%[%d+%]", "SuperMarkdownReviewKeyNav")
      hl_pattern(l_idx, "󰜥%s+Modified", "SuperMarkdownReviewDiffMod")
      hl_pattern(l_idx, "at Line %d+", "SuperMarkdownInlineCode")
      hl_pattern(l_idx, "%(new:%d+, old:%d+%)", "Comment")
      hl_pattern(l_idx, "%[󰀦 STALE APPROVAL%]", "SuperMarkdownReviewRejected")
      hl_pattern(l_idx, "%[󰅒 REQ/SPEC%]", "SuperMarkdownSpecReqId")
      hl_pattern(l_idx, "%[󰌾 RISK/SEC%]", "SuperMarkdownRiskHigh")
      hl_pattern(l_idx, "%[󰡷 DIAGRAM%]", "SuperMarkdownSpecBadgeImpl")
    elseif line:find("^%s*%[%d+%]%s+󰍴%s+Deleted") then
      hl_pattern(l_idx, "%[%d+%]", "SuperMarkdownReviewKeyNav")
      hl_pattern(l_idx, "󰍴%s+Deleted", "SuperMarkdownReviewDiffDel")
      hl_pattern(l_idx, "at Line %d+", "SuperMarkdownInlineCode")
      hl_pattern(l_idx, "%(new:%d+, old:%d+%)", "Comment")
      hl_pattern(l_idx, "%[󰀦 STALE APPROVAL%]", "SuperMarkdownReviewRejected")
      hl_pattern(l_idx, "%[󰅒 REQ/SPEC%]", "SuperMarkdownSpecReqId")
      hl_pattern(l_idx, "%[󰌾 RISK/SEC%]", "SuperMarkdownRiskHigh")
      hl_pattern(l_idx, "%[󰡷 DIAGRAM%]", "SuperMarkdownSpecBadgeImpl")
    elseif line:find("^%s*%+%s") then
      add_hl(l_idx, 0, -1, "SuperMarkdownDiffAddLine")
      hl_pattern(l_idx, "%+", "SuperMarkdownReviewDiffAdd")
    elseif line:find("^%s*%-%s") then
      add_hl(l_idx, 0, -1, "SuperMarkdownDiffDeleteLine")
      hl_pattern(l_idx, "%-", "SuperMarkdownReviewDiffDel")
    end
  end

  -- Bottom footer rows
  for _, fl in ipairs({ #lines - 2, #lines - 1 }) do
    hl_pattern(fl, "%[<CR>%]", "SuperMarkdownReviewKeyNav")
    hl_pattern(fl, "%[A%]", "SuperMarkdownReviewKeyApprove")
    hl_pattern(fl, "%[X%]", "SuperMarkdownReviewKeyReject")
    hl_pattern(fl, "%[u%]", "SuperMarkdownReviewKeyNav")
    hl_pattern(fl, "%[a%]", "SuperMarkdownReviewKeyApprove")
    hl_pattern(fl, "%[x%]", "SuperMarkdownReviewKeyReject")
    hl_pattern(fl, "%[%?%]", "SuperMarkdownReviewKeyQuestion")
    hl_pattern(fl, "%[b%]", "SuperMarkdownReviewKeyNav")
    hl_pattern(fl, "%[f%]", "SuperMarkdownReviewKeyNav")
    hl_pattern(fl, "%[s%]", "SuperMarkdownReviewKeyNav")
    hl_pattern(fl, "%[e%]", "SuperMarkdownReviewKeyExport")
    hl_pattern(fl, "%[r%]", "SuperMarkdownReviewKeyNav")
    hl_pattern(fl, "%[q%]", "Comment")
    hl_pattern(fl, "·", "SuperMarkdownDivider")
  end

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
  local km_opts = { buffer = dash_buf, silent = true, nowait = true }

  vim.keymap.set("n", "q", close_dash, km_opts)
  vim.keymap.set("n", "<Esc>", close_dash, km_opts)
  vim.keymap.set("n", "r", function()
    M.invalidate_cache(bufnr)
    M.open_diff_dashboard(bufnr, base_ref, opts)
  end, km_opts)
  vim.keymap.set("n", "f", function()
    M.open_diff_dashboard(bufnr, base_ref, { filter_high_signal = not filter_high })
  end, km_opts)
  vim.keymap.set("n", "b", function()
    close_dash()
    M.pick_base_ref(bufnr, function(chosen_ref)
      M.open_diff_dashboard(bufnr, chosen_ref, opts)
    end)
  end, km_opts)
  vim.keymap.set("n", "<CR>", function()
    local target_lnum = get_target_lnum()
    if target_lnum then
      close_dash()
      vim.api.nvim_win_set_cursor(0, { target_lnum, 0 })
      vim.cmd("normal! zvzz")
    end
  end, km_opts)
  vim.keymap.set("n", "A", function()
    local target_lnum = get_target_lnum()
    if target_lnum then
      M.accept_hunk_at_cursor(bufnr, target_lnum, { no_advance = true })
      M.open_diff_dashboard(bufnr, M.get_base_mode(bufnr), opts)
    end
  end, km_opts)
  vim.keymap.set("n", "X", function()
    local target_lnum = get_target_lnum()
    if target_lnum then
      M.revert_hunk_at_cursor(bufnr, target_lnum, { no_advance = true })
      M.open_diff_dashboard(bufnr, M.get_base_mode(bufnr), opts)
    end
  end, km_opts)
  vim.keymap.set("n", "u", function()
    local target_lnum = get_target_lnum()
    M.unstage_hunk_at_cursor(bufnr, target_lnum)
    M.open_diff_dashboard(bufnr, M.get_base_mode(bufnr), opts)
  end, km_opts)
  vim.keymap.set("n", "a", function()
    local target_lnum = get_target_lnum()
    if target_lnum then
      review.review_approve(bufnr, target_lnum)
      M.invalidate_cache(bufnr)
      M.open_diff_dashboard(bufnr, base_ref, opts)
    end
  end, km_opts)
  vim.keymap.set("n", "x", function()
    local target_lnum = get_target_lnum()
    if target_lnum then
      close_dash()
      review.review_reject(bufnr, nil, target_lnum)
    end
  end, km_opts)
  vim.keymap.set("n", "?", function()
    local target_lnum = get_target_lnum()
    if target_lnum then
      close_dash()
      review.review_question(bufnr, nil, target_lnum)
    end
  end, km_opts)
  vim.keymap.set("n", "s", function()
    close_dash()
    M.open_diff_split(bufnr, base_ref)
  end, km_opts)
  vim.keymap.set("n", "e", function()
    close_dash()
    review.review_export(bufnr)
  end, km_opts)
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

--- Toggle diff base cycling: index (Git Staged) -> HEAD [-> checkpoint if set]
--- @param bufnr number|nil
function M.toggle_base_mode(bufnr)
  bufnr = resolve_source_buf(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  diff_states[bufnr] = diff_states[bufnr] or {}
  local cur = M.get_base_mode(bufnr)
  local file_path = vim.api.nvim_buf_get_name(bufnr)
  local ginfo = get_git_info(file_path, false)
  local has_cp = checkpoint.has_checkpoint(bufnr)
  local next_ref
  if cur == "index" then
    next_ref = "HEAD"
  elseif cur == "HEAD" then
    if has_cp then
      next_ref = "checkpoint"
    elseif ginfo.is_git then
      next_ref = "index"
    else
      checkpoint.set_checkpoint(bufnr, { silent = true })
      next_ref = "checkpoint"
    end
  else
    next_ref = ginfo.is_git and "index" or "HEAD"
  end

  diff_states[bufnr].base_ref = next_ref
  M.invalidate_cache(bufnr)
  if not refresh_active_diff_splits(bufnr) then
    M.render(bufnr, { base_ref = next_ref })
  end
  local label = (next_ref == "index") and "git Index (:0 · Unreviewed Queue)"
    or ((next_ref == "checkpoint") and "Since Last Review (Checkpoint)" or ("git " .. next_ref))
  vim.notify("SuperMarkdown Diff Base ➔ " .. label .. " 󰄵", vim.log.levels.INFO)
end

--- Build a standalone unified diff patch (--unidiff-zero) for a single hunk to feed to `git apply --cached`.
--- When `opts.reverse` is true, builds a direct forward patch anchored at the target/index line (`raw_start_b`)
--- with old/new swapped so unstaging a single hunk never suffers line-offset drift from earlier staged hunks.
--- @param rel_path string repo-relative path
--- @param hunk table
--- @param opts? table { reverse?: boolean }
--- @return string patch
function M.build_hunk_patch(rel_path, hunk, opts)
  opts = opts or {}
  local sa = hunk.raw_start_a
  local ca = hunk.raw_count_a
  local sb = hunk.raw_start_b
  local cb = hunk.raw_count_b
  if sa == nil then
    ca = hunk.old_count or #(hunk.old_lines or {})
    cb = hunk.new_count or #(hunk.new_lines or {})
    sa = (ca == 0) and math.max(0, (hunk.old_start or 1) - 1) or (hunk.old_start or 1)
    sb = (cb == 0) and math.max(0, (hunk.start_line or 1) - 1) or (hunk.start_line or 1)
  end

  local old_ls = hunk.old_lines or {}
  local new_ls = hunk.new_lines or {}
  local hdr_sa, hdr_ca, hdr_sb, hdr_cb

  if opts.reverse then
    -- Direct patch turning `b` (current index) back into `a` (HEAD) for ONLY this hunk.
    -- Anchor at `sb` (the hunk's exact line in `b`/index) so cumulative deltas from earlier hunks do not shift it.
    hdr_ca = cb
    hdr_cb = ca
    hdr_sa = sb
    if cb == 0 then
      -- Pure delete in `b` right after line `sb`: re-insert `ca` lines at `sb + 1`
      hdr_sb = sb + 1
    elseif ca == 0 then
      -- Pure add in `b` starting at `sb`: remove `cb` lines, leaving line `sb - 1`
      hdr_sb = math.max(0, sb - 1)
    else
      hdr_sb = sb
    end
    old_ls, new_ls = new_ls, old_ls
  else
    -- Direct standalone patch turning `a` (current index) into `b` for ONLY this hunk.
    hdr_sa = sa
    hdr_ca = ca
    hdr_cb = cb
    if ca == 0 then
      hdr_sb = sa + 1
    elseif cb == 0 then
      hdr_sb = math.max(0, sa - 1)
    else
      hdr_sb = sa
    end
  end

  local patch_lines = {
    "diff --git a/" .. rel_path .. " b/" .. rel_path,
    "--- a/" .. rel_path,
    "+++ b/" .. rel_path,
    string.format("@@ -%d,%d +%d,%d @@", hdr_sa, hdr_ca, hdr_sb, hdr_cb),
  }
  for _, l in ipairs(old_ls) do
    table.insert(patch_lines, "-" .. l)
  end
  for _, l in ipairs(new_ls) do
    table.insert(patch_lines, "+" .. l)
  end
  return table.concat(patch_lines, "\n") .. "\n"
end

--- Stage a single diff hunk into the Git Index (`git apply --cached --unidiff-zero`)
--- @param bufnr number
--- @param hunk table
--- @return boolean ok, string|nil err
function M.stage_hunk(bufnr, hunk)
  if not (bufnr and vim.api.nvim_buf_is_valid(bufnr) and hunk) then
    return false, "invalid buffer or hunk"
  end
  local file_path = vim.api.nvim_buf_get_name(bufnr)
  local ginfo = get_git_info(file_path, false)
  if not (ginfo.is_git and ginfo.rel_path ~= "") then
    return false, "not in a git repository"
  end

  -- If untracked, mark intent-to-add so git apply --cached works hunk-by-hunk
  if not ginfo.tracked then
    run_git_sync({ "git", "-C", ginfo.root, "add", "-N", "--", ginfo.rel_path })
    git_file_cache[file_path] = nil
    ginfo = get_git_info(file_path, true)
  end

  local patch = M.build_hunk_patch(ginfo.rel_path, hunk)
  local out, code, stderr = run_git_sync({ "git", "-C", ginfo.root, "apply", "--cached", "--unidiff-zero", "--whitespace=nowarn", "-" }, patch)
  if code ~= 0 then
    local err_msg = vim.trim((stderr ~= "" and stderr) or out or "git apply --cached failed")
    return false, err_msg
  end
  return true, nil
end

local function parse_branch_list(out)
  local seen = {}
  local branches = {}
  for _, line in ipairs(vim.split(out or "", "\n", { trimempty = true })) do
    local b = vim.trim(line)
    if b ~= "" and not b:match("/HEAD$") and b ~= "HEAD" and not b:match("^%(HEAD detached") and not seen[b] then
      seen[b] = true
      table.insert(branches, b)
    end
  end
  return branches
end

--- List all local and remote git branches for the buffer's repository (cached + optional non-blocking async refresh)
--- @param bufnr? number
--- @param opts? { non_blocking?: boolean }
--- @return string[] branches
function M.list_git_branches(bufnr, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then return {} end
  local file_path = vim.api.nvim_buf_get_name(bufnr)
  local ginfo = get_git_info(file_path, false)
  if not (ginfo.is_git and ginfo.root ~= "") then return {} end

  local now = vim.uv.hrtime()
  local sig = git_state_sig(ginfo.git_dir)
  local cached = branches_cache[ginfo.root]
  if cached and ((sig and cached.state_sig == sig) or (now - cached.ts) < BRANCHES_TTL_NS) then
    return cached.branches
  end

  if opts and opts.non_blocking then
    if not branches_inflight[ginfo.root] then
      branches_inflight[ginfo.root] = true
      run_git_async({ "git", "-C", ginfo.root, "branch", "-a", "--format=%(refname:short)" }, function(out, code)
        branches_inflight[ginfo.root] = nil
        if code == 0 then
          branches_cache[ginfo.root] = {
            branches = parse_branch_list(out),
            state_sig = sig,
            ts = vim.uv.hrtime(),
          }
          cache_generation = cache_generation + 1
        end
      end)
    end
    return cached and cached.branches or {}
  end

  local out, code = run_git_sync({ "git", "-C", ginfo.root, "branch", "-a", "--format=%(refname:short)" })
  if code ~= 0 or not out or out == "" then
    return {}
  end
  local branches = parse_branch_list(out)
  branches_cache[ginfo.root] = { branches = branches, state_sig = sig, ts = now }
  return branches
end

--- Interactive Diff Base Picker: Git Index, HEAD, Branch Merge-Base, All Git Branches, Recent Commits, Checkpoint
--- @param bufnr? number
--- @param on_chosen? fun(base_ref: string)
--- @param opts? table { prompt?: string, include_off?: boolean, on_off?: fun() }
function M.pick_base_ref(bufnr, on_chosen, opts)
  bufnr = resolve_source_buf(bufnr)
  opts = opts or {}
  if not vim.api.nvim_buf_is_valid(bufnr) then return end

  local file_path = vim.api.nvim_buf_get_name(bufnr)
  local ginfo = get_git_info(file_path, false)
  local cur_ref = M.get_base_mode(bufnr)

  local choices = {}
  local added_refs = {}
  local function add_choice(ref, label)
    if added_refs[ref] then return end
    added_refs[ref] = true
    local mark = (ref == cur_ref) and "● " or "  "
    table.insert(choices, { ref = ref, label = mark .. label })
  end

  if opts.include_off then
    table.insert(choices, { ref = "__off__", label = "✕ Exit Focus Changes (show full document)" })
  end

  if ginfo.is_git and ginfo.rel_path ~= "" then
    add_choice("HEAD", "Git HEAD                — All uncommitted changes since last commit")
    add_choice("index", "Git Index (:0)          — Unreviewed queue (staged hunks = reviewed)")
    local mb_sha, mb_branch = resolve_merge_base(ginfo.root, ginfo.git_dir)
    if mb_sha then
      add_choice("merge-base", string.format("Branch Merge-Base (%s) — Full branch/PR spec diff", mb_branch or "main"))
    end

    -- Add all local & remote git branches
    for _, br in ipairs(M.list_git_branches(bufnr)) do
      add_choice(br, string.format("Branch %-16s — Compare against branch '%s'", br, br))
    end
  end

  local cp_hint = checkpoint.has_checkpoint(bufnr) and "saved snapshot" or "creates snapshot now"
  add_choice("checkpoint", string.format("Local Review Checkpoint — Since Last Review (%s)", cp_hint))

  -- Add recent commits touching this spec file
  if ginfo.is_git and ginfo.rel_path ~= "" then
    local log_out, log_code = run_git_sync({ "git", "-C", ginfo.root, "log", "-n", "10", "--format=%h\t%cr\t%s", "--", ginfo.rel_path })
    if log_code == 0 and log_out ~= "" then
      for _, row in ipairs(vim.split(log_out, "\n", { trimempty = true })) do
        local sha, rel_time, subj = row:match("^([^\t]+)\t([^\t]+)\t(.*)$")
        if sha then
          add_choice(sha, string.format("Commit %-8s (%s) — %s", sha, rel_time or "", (subj or ""):sub(1, 60)))
        end
      end
    end
  end

  vim.ui.select(choices, {
    prompt = opts.prompt or "Select Spec Diff Base (HEAD / branch / commit):",
    format_item = function(item) return item.label end,
  }, function(choice)
    if not choice then return end
    if choice.ref == "__off__" then
      if type(opts.on_off) == "function" then
        opts.on_off()
      end
      return
    end
    if choice.ref == "checkpoint" and not checkpoint.has_checkpoint(bufnr) then
      checkpoint.set_checkpoint(bufnr, { silent = true })
    end
    diff_states[bufnr] = diff_states[bufnr] or {}
    diff_states[bufnr].base_ref = choice.ref
    M.invalidate_cache(bufnr)
    if not refresh_active_diff_splits(bufnr) then
      M.render(bufnr, { base_ref = choice.ref })
    end
    vim.notify("SuperMarkdown Diff Base ➔ " .. choice.ref .. " 󰄵", vim.log.levels.INFO)
    if type(on_chosen) == "function" then
      on_chosen(choice.ref)
    end
  end)
end

--- Find the diff hunk covering or nearest to `lnum`
--- @param bufnr number|nil
--- @param lnum number|nil 1-indexed line number
--- @param base_ref? string
--- @return table|nil hunk, number|nil idx
function M.get_hunk_at(bufnr, lnum, base_ref)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  lnum = lnum or vim.api.nvim_win_get_cursor(0)[1]
  local hunks = M.compute_diff(bufnr, base_ref)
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

--- Accept the diff hunk under cursor:
--- - In a git repo with `stage_on_accept = true` and base `index` or `HEAD`, stages ONLY that hunk
---   into the Git Index (`git apply --cached`), so git stays the source of truth for reviewed changes.
--- - Otherwise (non-git, `checkpoint`, or historical commit ref), advances only that hunk in checkpoint.
--- @param bufnr number|nil
--- @param lnum number|nil
--- @param opts table|nil { no_advance?: boolean, silent?: boolean }
--- @return boolean ok
function M.accept_hunk_at_cursor(bufnr, lnum, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}
  local cfg = get_diff_opts()
  local cur_base = M.get_base_mode(bufnr)
  local file_path = vim.api.nvim_buf_get_name(bufnr)
  local ginfo = get_git_info(file_path, false)

  local use_git_stage = cfg.stage_on_accept and ginfo.is_git and ginfo.rel_path ~= "" and (cur_base == "index" or cur_base == "HEAD")

  if use_git_stage then
    -- Compute hunk specifically against git index (:0) so patch applies cleanly to index
    local idx_hunk = M.get_hunk_at(bufnr, lnum, "index")
    if not idx_hunk then
      if not opts.silent then
        local staged = M.get_staged_summary(bufnr)
        if staged and staged.hunk_count > 0 then
          vim.notify("SuperMarkdown: Hunk is already staged in git index (press 'u' or <leader>mdu to unstage).", vim.log.levels.INFO)
        else
          vim.notify("SuperMarkdown: No unstaged diff hunk at cursor to stage.", vim.log.levels.INFO)
        end
      end
      return false
    end
    local ok, err = M.stage_hunk(bufnr, idx_hunk)
    if not ok then
      if not opts.silent then
        vim.notify("SuperMarkdown: Could not stage hunk (" .. tostring(err) .. ")", vim.log.levels.WARN)
      end
      return false
    end
    diff_states[bufnr] = diff_states[bufnr] or {}
    diff_states[bufnr].base_ref = "index"
    M.invalidate_cache(bufnr)
    if not refresh_active_diff_splits(bufnr) then
      M.render(bufnr, { base_ref = "index" })
    end
    local rem = M.compute_diff(bufnr, "index")
    if not opts.silent then
      vim.notify(
        string.format("SuperMarkdown: Staged hunk at L%d into git index 󰄵 (%d unreviewed remaining)", idx_hunk.start_line or 1, #rem),
        vim.log.levels.INFO
      )
    end
    if cfg.auto_advance_on_triage and not opts.no_advance and #rem > 0 and vim.api.nvim_get_current_buf() == bufnr then
      M.jump_next(bufnr)
    end
    return true
  end

  local hunk = M.get_hunk_at(bufnr, lnum)
  if not hunk then
    if not opts.silent then
      vim.notify("SuperMarkdown: No diff hunk at cursor to accept.", vim.log.levels.INFO)
    end
    return false
  end
  local base_lines = M.get_base_lines(bufnr)
  local ok = checkpoint.accept_hunk(bufnr, hunk, base_lines)
  if ok then
    diff_states[bufnr] = diff_states[bufnr] or {}
    diff_states[bufnr].base_ref = "checkpoint"
    M.invalidate_cache(bufnr)
    if not refresh_active_diff_splits(bufnr) then
      M.render(bufnr, { base_ref = "checkpoint" })
    end
    if not opts.silent then
      vim.notify(string.format("SuperMarkdown: Accepted hunk at L%d into review checkpoint 󰄵", hunk.start_line or hunk.new_start or 1), vim.log.levels.INFO)
    end
  end
  return ok
end

--- Unstage the staged git hunk at or near cursor back to HEAD so it returns to the unreviewed queue
--- @param bufnr number|nil
--- @param lnum number|nil
--- @param opts table|nil { silent?: boolean }
--- @return boolean ok
function M.unstage_hunk_at_cursor(bufnr, lnum, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}
  local file_path = vim.api.nvim_buf_get_name(bufnr)
  local ginfo = get_git_info(file_path, false)
  if not (ginfo.is_git and ginfo.rel_path ~= "") then
    if not opts.silent then
      vim.notify("SuperMarkdown: File is not in a git repository.", vim.log.levels.WARN)
    end
    return false
  end

  local staged = M.get_staged_summary(bufnr)
  if not staged or staged.hunk_count == 0 then
    if not opts.silent then
      vim.notify("SuperMarkdown: No staged hunks to unstage.", vim.log.levels.INFO)
    end
    return false
  end

  lnum = lnum or vim.api.nvim_win_get_cursor(0)[1]
  local target_hunk = nil
  local best_dist = math.huge
  for _, h in ipairs(staged.hunks) do
    local s = h.start_line or 1
    local e = h.end_line or s
    if lnum >= s and lnum <= e then
      target_hunk = h
      break
    end
    local d = math.min(math.abs(lnum - s), math.abs(lnum - e))
    if d < best_dist then
      best_dist = d
      target_hunk = h
    end
  end

  if not target_hunk then return false end

  local patch = M.build_hunk_patch(ginfo.rel_path, target_hunk, { reverse = true })
  local out, code, stderr = run_git_sync({ "git", "-C", ginfo.root, "apply", "--cached", "--unidiff-zero", "--whitespace=nowarn", "-" }, patch)
  if code ~= 0 then
    if not opts.silent then
      local err_msg = vim.trim((stderr ~= "" and stderr) or out or "failed")
      vim.notify("SuperMarkdown: Could not unstage hunk (" .. err_msg .. ")", vim.log.levels.WARN)
    end
    return false
  end

  M.invalidate_cache(bufnr)
  if not refresh_active_diff_splits(bufnr) then
    if diff_states[bufnr] and diff_states[bufnr].enabled then
      M.render(bufnr)
    else
      notify_ui_refresh(bufnr)
    end
  end
  if not opts.silent then
    vim.notify(string.format("SuperMarkdown: Unstaged hunk at L%d back to unreviewed queue 󰕌", target_hunk.start_line or 1), vim.log.levels.INFO)
  end
  return true
end

--- Revert the diff hunk under cursor back to its base/index/checkpoint lines (REQ-06)
--- @param bufnr number|nil
--- @param lnum number|nil
--- @param opts table|nil { no_advance?: boolean, silent?: boolean }
--- @return boolean ok
function M.revert_hunk_at_cursor(bufnr, lnum, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}
  local cfg = get_diff_opts()
  local hunk = M.get_hunk_at(bufnr, lnum)
  if not hunk then
    if not opts.silent then
      vim.notify("SuperMarkdown: No diff hunk at cursor to revert.", vim.log.levels.INFO)
    end
    return false
  end
  local ok = checkpoint.revert_hunk(bufnr, hunk)
  if ok then
    M.invalidate_cache(bufnr)
    if not refresh_active_diff_splits(bufnr) then
      if diff_states[bufnr] and diff_states[bufnr].enabled then
        M.render(bufnr)
      else
        notify_ui_refresh(bufnr)
      end
    end
    if not opts.silent then
      vim.notify(string.format("SuperMarkdown: Reverted hunk at L%d to base 󰕌", hunk.start_line or hunk.new_start or 1), vim.log.levels.INFO)
    end
    local rem = M.compute_diff(bufnr)
    if cfg.auto_advance_on_triage and not opts.no_advance and #rem > 0 and vim.api.nvim_get_current_buf() == bufnr then
      M.jump_next(bufnr)
    end
  end
  return ok
end

--- Accept / Stage ALL diff hunks inside the current markdown section
--- @param bufnr? number
--- @param lnum? number
--- @return number count
function M.accept_section_at_cursor(bufnr, lnum)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  lnum = lnum or vim.api.nvim_win_get_cursor(0)[1]
  local sec = analyzer.get_section_at(bufnr, lnum)
  if not sec then
    vim.notify("SuperMarkdown: Cursor is not inside a markdown section.", vim.log.levels.INFO)
    return 0
  end

  local cfg = get_diff_opts()
  local cur_base = M.get_base_mode(bufnr)
  local file_path = vim.api.nvim_buf_get_name(bufnr)
  local ginfo = get_git_info(file_path, false)
  local target_base = (cfg.stage_on_accept and ginfo.is_git and ginfo.rel_path ~= "" and (cur_base == "index" or cur_base == "HEAD")) and "index" or cur_base

  local hunks = M.compute_diff(bufnr, target_base)
  local sec_hunks = {}
  for _, h in ipairs(hunks) do
    local hs = h.start_line or 1
    local he = h.end_line or hs
    if hs <= sec.end_lnum and he >= sec.lnum then
      table.insert(sec_hunks, h)
    end
  end

  if #sec_hunks == 0 then
    vim.notify("SuperMarkdown: No unreviewed hunks in section '" .. sec.title .. "'.", vim.log.levels.INFO)
    return 0
  end

  -- Apply in reverse order so earlier line numbers remain exact
  local applied = 0
  for i = #sec_hunks, 1, -1 do
    if M.accept_hunk_at_cursor(bufnr, sec_hunks[i].start_line, { no_advance = true, silent = true }) then
      applied = applied + 1
    end
  end

  vim.notify(string.format("SuperMarkdown: Accepted/staged %d hunk(s) in section '%s' 󰄵", applied, sec.title), vim.log.levels.INFO)
  return applied
end

--- Revert ALL diff hunks inside the current markdown section back to base
--- @param bufnr? number
--- @param lnum? number
--- @return number count
function M.revert_section_at_cursor(bufnr, lnum)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  lnum = lnum or vim.api.nvim_win_get_cursor(0)[1]
  local sec = analyzer.get_section_at(bufnr, lnum)
  if not sec then
    vim.notify("SuperMarkdown: Cursor is not inside a markdown section.", vim.log.levels.INFO)
    return 0
  end

  local hunks = M.compute_diff(bufnr)
  local sec_hunks = {}
  for _, h in ipairs(hunks) do
    local hs = h.start_line or 1
    local he = h.end_line or hs
    if hs <= sec.end_lnum and he >= sec.lnum then
      table.insert(sec_hunks, h)
    end
  end

  if #sec_hunks == 0 then
    vim.notify("SuperMarkdown: No diff hunks to revert in section '" .. sec.title .. "'.", vim.log.levels.INFO)
    return 0
  end

  -- Revert in reverse order so earlier line numbers stay exact
  local reverted = 0
  for i = #sec_hunks, 1, -1 do
    if checkpoint.revert_hunk(bufnr, sec_hunks[i]) then
      reverted = reverted + 1
    end
  end

  if reverted > 0 then
    M.invalidate_cache(bufnr)
    if not refresh_active_diff_splits(bufnr) then
      if diff_states[bufnr] and diff_states[bufnr].enabled then
        M.render(bufnr)
      else
        notify_ui_refresh(bufnr)
      end
    end
  end

  vim.notify(string.format("SuperMarkdown: Reverted %d hunk(s) in section '%s' 󰕌", reverted, sec.title), vim.log.levels.INFO)
  return reverted
end

--- Open a floating diff showing exact changes inside a STALE APPROVAL section since human approval
--- @param bufnr? number
--- @param lnum? number
function M.open_stale_approval_diff(bufnr, lnum)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  lnum = lnum or vim.api.nvim_win_get_cursor(0)[1]
  local sec = analyzer.get_section_at(bufnr, lnum)
  if not sec then
    vim.notify("SuperMarkdown: Move cursor into an approved section to inspect approval drift.", vim.log.levels.INFO)
    return
  end

  local approved_lines, meta = checkpoint.get_section_approved_lines(bufnr, sec)
  if not approved_lines then
    vim.notify("SuperMarkdown: No saved approval snapshot for '" .. sec.title .. "' (re-approve section to capture snapshot).", vim.log.levels.WARN)
    return
  end

  local buf_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local cur_sec_lines = {}
  for i = math.max(1, sec.lnum), math.min(#buf_lines, sec.end_lnum) do
    local l = buf_lines[i] or ""
    if not l:match("^%s*>%s*%[!APPROVED%]")
      and not l:match("^%s*>%s*%[!REJECTED%]")
      and not l:match("^%s*>%s*%[!REVIEW%]") then
      table.insert(cur_sec_lines, l)
    end
  end

  local hunks, stats = M.diff_lines(approved_lines, cur_sec_lines)
  local out = {
    string.format(" 󰀦 Approval Drift Diff: %s", sec.title),
    string.format(" Approved at: %s   │   Delta: +%d Added · ~%d Modified · -%d Deleted",
      meta and meta.approved_at and os.date("%Y-%m-%d %H:%M", meta.approved_at) or "unknown",
      stats.added or 0, stats.modified or 0, stats.deleted or 0),
    "──────────────────────────────────────────────────────────────────────────────",
  }

  if #hunks == 0 then
    table.insert(out, "   󰄵 Section matches your approved snapshot — no drift detected!")
  else
    for idx, h in ipairs(hunks) do
      table.insert(out, string.format("   [%d] %s (section line +%d)", idx, h.type:upper(), h.start_line))
      for _, ol in ipairs(h.old_lines or {}) do
        table.insert(out, "     - " .. ol)
      end
      for _, nl in ipairs(h.new_lines or {}) do
        table.insert(out, "     + " .. nl)
      end
    end
  end
  table.insert(out, "──────────────────────────────────────────────────────────────────────────────")
  table.insert(out, " [a]: Re-Approve Section (update snapshot) · [q/<Esc>]: Close")

  local fbuf = vim.api.nvim_create_buf(false, true)
  vim.bo[fbuf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(fbuf, 0, -1, false, out)
  vim.bo[fbuf].modifiable = false

  local w = math.min(96, math.floor(vim.o.columns * 0.85))
  local h_win = math.min(#out + 2, math.floor(vim.o.lines * 0.75))
  local win = vim.api.nvim_open_win(fbuf, true, {
    relative = "editor",
    width = w,
    height = h_win,
    row = math.floor((vim.o.lines - h_win) / 2),
    col = math.floor((vim.o.columns - w) / 2),
    border = "rounded",
    title = " 󰀦 Approval Drift Inspector ",
    title_pos = "center",
  })

  local ns = vim.api.nvim_create_namespace("super_markdown_stale_diff")
  for idx, l in ipairs(out) do
    if l:match("^%s*%-%s") then
      pcall(vim.api.nvim_buf_add_highlight, fbuf, ns, "SuperMarkdownDiffDeleteLine", idx - 1, 0, -1)
    elseif l:match("^%s*%+%s") then
      pcall(vim.api.nvim_buf_add_highlight, fbuf, ns, "SuperMarkdownDiffAddLine", idx - 1, 0, -1)
    elseif idx == 1 then
      pcall(vim.api.nvim_buf_add_highlight, fbuf, ns, "SuperMarkdownReviewRejected", 0, 0, -1)
    end
  end

  local bopts = { buffer = fbuf, silent = true, nowait = true }
  local function close_win()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end
  vim.keymap.set("n", "q", close_win, bopts)
  vim.keymap.set("n", "<Esc>", close_win, bopts)
  vim.keymap.set("n", "a", function()
    close_win()
    require("super-markdown.spec.review").review_approve(bufnr, sec.lnum)
  end, bopts)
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
--- @param opts table|nil { base_ref?: string, dim_unchanged?: boolean, jump_first?: boolean }
--- @return boolean active
function M.toggle_changed_only(bufnr, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}
  if not vim.api.nvim_buf_is_valid(bufnr) then return false end
  diff_states[bufnr] = diff_states[bufnr] or {}

  local next_state
  if opts.force_enable ~= nil then
    next_state = opts.force_enable == true
  else
    next_state = not (diff_states[bufnr].changed_only == true)
  end
  diff_states[bufnr].changed_only = next_state

  local folds = require("super-markdown.folds")
  local focus = require("super-markdown.focus")
  if not next_state then
    folds.expand_all()
    if focus.is_enabled(bufnr) and focus.get_scope(bufnr) == "changes" then
      focus.disable(bufnr)
    end
    vim.notify("SuperMarkdown: Changed-Only View OFF (all sections expanded)", vim.log.levels.INFO)
    return false
  end

  local target_ref = opts.base_ref or diff_states[bufnr].base_ref or get_diff_opts().base_ref
  diff_states[bufnr].base_ref = target_ref
  M.invalidate_cache(bufnr)
  M.render(bufnr, { base_ref = target_ref })

  local hunks = M.compute_diff(bufnr, target_ref)
  local sec_diffs = M.get_section_diffs(bufnr, target_ref)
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

  if keep_count == 0 and #hunks == 0 then
    diff_states[bufnr].changed_only = false
    if focus.is_enabled(bufnr) and focus.get_scope(bufnr) == "changes" then
      focus.disable(bufnr)
    end
    vim.notify(string.format("SuperMarkdown: No changes found compared to '%s'.", target_ref), vim.log.levels.INFO)
    return false
  end

  if keep_count > 0 then
    folds.collapse_unchanged(bufnr, keep_set)
  end

  if opts.dim_unchanged then
    focus.enable(bufnr, "changes")
  end

  if opts.jump_first and #hunks > 0 and vim.api.nvim_get_current_buf() == bufnr then
    pcall(vim.api.nvim_win_set_cursor, 0, { hunks[1].start_line, 0 })
    pcall(vim.cmd, "normal! zvzz")
  end

  vim.notify(
    string.format(
      "SuperMarkdown: Focusing changes vs '%s' — %d section(s), %d hunk(s) (press ]c to jump · <leader>mD to exit)",
      target_ref, math.max(1, keep_count), #hunks
    ),
    vim.log.levels.INFO
  )
  return true
end

--- Focus ONLY the changes compared to HEAD or another git branch/ref of choice.
--- Combines: diff vs chosen ref + folding unchanged sections + dimming unchanged lines inside open sections.
--- @param bufnr? number
--- @param base_ref? string ("HEAD", branch name like "main", "merge-base", "index", "checkpoint", "off", or nil to pick interactively)
--- @return boolean|nil active
function M.focus_changes(bufnr, base_ref)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then return false end

  if base_ref == "off" or base_ref == "disable" or base_ref == "clear" then
    return M.toggle_changed_only(bufnr, { force_enable = false })
  end

  if base_ref and base_ref ~= "" then
    return M.toggle_changed_only(bufnr, {
      force_enable = true,
      base_ref = base_ref,
      dim_unchanged = true,
      jump_first = true,
    })
  end

  -- Interactive picker: pick HEAD, index, merge-base, or any branch/commit (plus Exit if already active)
  local already_active = M.is_changed_only(bufnr)
  M.pick_base_ref(bufnr, function(chosen_ref)
    M.toggle_changed_only(bufnr, {
      force_enable = true,
      base_ref = chosen_ref,
      dim_unchanged = true,
      jump_first = true,
    })
  end, {
    prompt = "Focus ONLY Changes Compared To (HEAD / Branch / Commit):",
    include_off = already_active,
    on_off = function()
      M.toggle_changed_only(bufnr, { force_enable = false })
    end,
  })
  return nil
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
