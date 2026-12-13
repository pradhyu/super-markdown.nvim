local M = {}

-- In-memory checkpoint cache keyed by file key (or "buf:<bufnr>" for unnamed buffers)
local mem_store = {}

local function get_checkpoint_dir()
  local dir = vim.fn.stdpath("cache") .. "/super_markdown/checkpoints"
  if vim.fn.isdirectory(dir) == 0 then
    pcall(vim.fn.mkdir, dir, "p")
  end
  return dir
end

local function get_buf_key(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil, nil
  end
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name and name ~= "" then
    local abs = vim.fn.fnamemodify(name, ":p")
    return vim.fn.sha256(abs):sub(1, 24), abs
  end
  return "buf_" .. tostring(bufnr), nil
end

local function get_store_path(key)
  return get_checkpoint_dir() .. "/" .. key .. ".json"
end

local function load_record(bufnr)
  local key, abs = get_buf_key(bufnr)
  if not key then return nil, nil, nil end
  if mem_store[key] then
    return mem_store[key], key, abs
  end
  if abs then
    local path = get_store_path(key)
    local f = io.open(path, "r")
    if f then
      local raw = f:read("*a")
      f:close()
      local ok, data = pcall(vim.json.decode, raw or "")
      if ok and type(data) == "table" then
        mem_store[key] = data
        return data, key, abs
      end
    end
  end
  return nil, key, abs
end

local function save_record(bufnr, rec)
  local key, abs = get_buf_key(bufnr)
  if not key then return false end
  mem_store[key] = rec
  if abs then
    local ok, encoded = pcall(vim.json.encode, rec)
    if ok then
      local path = get_store_path(key)
      local f = io.open(path, "w")
      if f then
        f:write(encoded)
        f:close()
      end
    end
  end
  return true
end

--- Slugify a section title for stable approval tracking across line shifts
--- @param title string
--- @return string
function M.slugify(title)
  return (tostring(title or ""):lower():gsub("[^%w]+", "-"):gsub("^-+", ""):gsub("-+$", ""))
end

--- Compute a deterministic 12-char SHA-256 hash of a section's body lines
--- Excludes human review badge lines (> [!APPROVED], > [!REJECTED], > [!REVIEW]) so
--- inserting/updating badges does not trigger false approval drift.
--- @param lines string[]
--- @param start_lnum number 1-indexed inclusive
--- @param end_lnum number 1-indexed inclusive
--- @return string hash
function M.section_hash(lines, start_lnum, end_lnum)
  local parts = {}
  local s = math.max(1, start_lnum or 1)
  local e = math.min(#lines, end_lnum or #lines)
  for i = s, e do
    local l = lines[i] or ""
    if not l:match("^%s*>%s*%[!APPROVED%]")
      and not l:match("^%s*>%s*%[!REJECTED%]")
      and not l:match("^%s*>%s*%[!REVIEW%]") then
      table.insert(parts, l)
    end
  end
  return vim.fn.sha256(table.concat(parts, "\n")):sub(1, 12)
end

--- Save current buffer lines as the human review checkpoint ("Since Last Review")
--- @param bufnr number|nil
--- @param opts table|nil { silent?: boolean }
--- @return boolean ok
function M.set_checkpoint(bufnr, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}
  if not vim.api.nvim_buf_is_valid(bufnr) then return false end

  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local existing, _, abs = load_record(bufnr)
  local rec = existing or {}
  rec.filepath = abs or ("buf:" .. tostring(bufnr))
  rec.updated_at = os.time()
  rec.lines = lines
  rec.approved_hashes = rec.approved_hashes or {}
  save_record(bufnr, rec)

  if not opts.silent then
    vim.notify(
      string.format("SuperMarkdown: Review checkpoint set (%d lines) — future diffs can compare 'Since Last Review' 󰄵", #lines),
      vim.log.levels.INFO
    )
  end
  return true
end

--- Clear saved review checkpoint for buffer (diff falls back to git HEAD)
--- @param bufnr number|nil
--- @param opts table|nil { silent?: boolean }
function M.clear_checkpoint(bufnr, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}
  local rec, key, abs = load_record(bufnr)
  if rec then
    rec.lines = nil
    rec.updated_at = nil
    if not rec.approved_hashes or vim.tbl_isempty(rec.approved_hashes) then
      mem_store[key] = nil
      if abs then
        pcall(os.remove, get_store_path(key))
      end
    else
      save_record(bufnr, rec)
    end
  end
  if not opts.silent then
    vim.notify("SuperMarkdown: Review checkpoint cleared (diffing against git HEAD)", vim.log.levels.INFO)
  end
end

--- Return whether a saved review checkpoint exists for this buffer
--- @param bufnr number|nil
--- @return boolean
function M.has_checkpoint(bufnr)
  local rec = load_record(bufnr)
  return rec ~= nil and type(rec.lines) == "table"
end

--- Return saved checkpoint lines and metadata for this buffer
--- @param bufnr number|nil
--- @return string[]|nil lines, table|nil meta
function M.get_checkpoint_lines(bufnr)
  local rec = load_record(bufnr)
  if rec and type(rec.lines) == "table" then
    return vim.deepcopy(rec.lines), { updated_at = rec.updated_at, filepath = rec.filepath }
  end
  return nil, nil
end

--- Record a section's content hash and body snapshot upon human approval (REQ-08)
--- @param bufnr number
--- @param sec table section from analyzer { title, lnum, end_lnum }
function M.record_section_approval(bufnr, sec)
  if not (bufnr and vim.api.nvim_buf_is_valid(bufnr) and sec) then return end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local slug = M.slugify(sec.title)
  if slug == "" then return end

  local s = math.max(1, sec.lnum or 1)
  local e = math.min(#lines, sec.end_lnum or #lines)
  local snapshot = {}
  for i = s, e do
    local l = lines[i] or ""
    if not l:match("^%s*>%s*%[!APPROVED%]")
      and not l:match("^%s*>%s*%[!REJECTED%]")
      and not l:match("^%s*>%s*%[!REVIEW%]") then
      table.insert(snapshot, l)
    end
  end

  local hash = M.section_hash(lines, sec.lnum, sec.end_lnum)
  local existing, _, abs = load_record(bufnr)
  local rec = existing or { filepath = abs or ("buf:" .. tostring(bufnr)) }
  rec.approved_hashes = rec.approved_hashes or {}
  rec.approved_hashes[slug] = {
    title = sec.title,
    hash = hash,
    approved_at = os.time(),
    lines = snapshot,
  }
  save_record(bufnr, rec)
end

--- Return the saved approved snapshot lines for a section (for Approval Drift diffing)
--- @param bufnr number
--- @param sec table|string section table or title
--- @return string[]|nil lines, table|nil meta
function M.get_section_approved_lines(bufnr, sec)
  if not (bufnr and vim.api.nvim_buf_is_valid(bufnr) and sec) then return nil, nil end
  local rec = load_record(bufnr)
  if not (rec and rec.approved_hashes) then return nil, nil end
  local title = type(sec) == "table" and sec.title or tostring(sec)
  local slug = M.slugify(title)
  local saved = rec.approved_hashes[slug]
  if saved and type(saved.lines) == "table" then
    return vim.deepcopy(saved.lines), { title = saved.title, approved_at = saved.approved_at, hash = saved.hash }
  end
  return nil, nil
end

--- Remove a section's approval hash (e.g. when rejected/revision requested)
--- @param bufnr number
--- @param sec table section from analyzer { title }
function M.clear_section_approval(bufnr, sec)
  if not (bufnr and vim.api.nvim_buf_is_valid(bufnr) and sec) then return end
  local rec = load_record(bufnr)
  if not (rec and rec.approved_hashes) then return end
  local slug = M.slugify(sec.title)
  if rec.approved_hashes[slug] then
    rec.approved_hashes[slug] = nil
    save_record(bufnr, rec)
  end
end

--- Check every section in an analyzer result for Approval Drift (REQ-08)
--- Mutates `sec.approval_stale = true` when an APPROVED section's body changed after approval.
--- @param bufnr number
--- @param analysis table result from analyzer.analyze(bufnr)
--- @return table[] stale_sections
function M.check_approval_drift(bufnr, analysis, preloaded_lines)
  local stale = {}
  if not (bufnr and vim.api.nvim_buf_is_valid(bufnr) and analysis and analysis.sections) then
    return stale
  end
  local rec = load_record(bufnr)
  if not (rec and rec.approved_hashes and next(rec.approved_hashes) ~= nil) then
    return stale
  end

  local lines = preloaded_lines or vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  for _, sec in ipairs(analysis.sections) do
    local slug = M.slugify(sec.title)
    local saved = rec.approved_hashes[slug]
    if saved and saved.hash and sec.review_status == "APPROVED" then
      local cur_hash = M.section_hash(lines, sec.lnum, sec.end_lnum)
      if cur_hash ~= saved.hash then
        sec.approval_stale = true
        sec.approved_hash = saved.hash
        sec.current_hash = cur_hash
        table.insert(stale, sec)
      else
        sec.approval_stale = false
      end
    end
  end
  return stale
end

--- Accept a single diff hunk by advancing ONLY that hunk in the stored checkpoint lines (REQ-06)
--- If no checkpoint exists yet, seeds one from `base_lines` first so other hunks remain visible.
--- @param bufnr number
--- @param hunk table { type, old_start, old_count, new_start, new_count, old_lines, new_lines }
--- @param base_lines string[]|nil fallback base lines if no checkpoint exists yet
--- @return boolean ok
function M.accept_hunk(bufnr, hunk, base_lines)
  if not (bufnr and vim.api.nvim_buf_is_valid(bufnr) and hunk) then return false end
  local cp_lines = M.get_checkpoint_lines(bufnr)
  if not cp_lines then
    if type(base_lines) ~= "table" then
      return false
    end
    cp_lines = vim.deepcopy(base_lines)
  end

  local out = {}
  local old_start = hunk.old_start or 1
  local old_count = hunk.old_count or #(hunk.old_lines or {})
  local new_lines = hunk.new_lines or {}

  -- For pure additions (`old_count == 0`), insert after `old_start` (or at 1 if old_start == 0)
  local before_end
  local after_start
  if old_count == 0 then
    before_end = math.max(0, math.min(#cp_lines, old_start))
    after_start = before_end + 1
  else
    before_end = math.max(0, math.min(#cp_lines, old_start - 1))
    after_start = math.min(#cp_lines + 1, old_start + old_count)
  end

  for i = 1, before_end do
    table.insert(out, cp_lines[i])
  end
  for _, nl in ipairs(new_lines) do
    table.insert(out, nl)
  end
  for i = after_start, #cp_lines do
    table.insert(out, cp_lines[i])
  end

  local existing, _, abs = load_record(bufnr)
  local rec = existing or { filepath = abs or ("buf:" .. tostring(bufnr)) }
  rec.updated_at = os.time()
  rec.lines = out
  rec.approved_hashes = rec.approved_hashes or {}
  save_record(bufnr, rec)
  return true
end

--- Revert a single diff hunk in the active buffer back to its base/checkpoint lines (REQ-06)
--- @param bufnr number
--- @param hunk table { type, new_start, new_count, old_lines }
--- @return boolean ok
function M.revert_hunk(bufnr, hunk)
  if not (bufnr and vim.api.nvim_buf_is_valid(bufnr) and hunk) then return false end
  if not vim.bo[bufnr].modifiable then return false end

  local old_lines = hunk.old_lines or {}
  local new_start = math.max(1, hunk.start_line or hunk.new_start or 1)
  local new_count = hunk.new_count or #(hunk.new_lines or {})

  if hunk.type == "delete" or new_count == 0 then
    -- Re-insert deleted lines at anchor
    local insert_at = hunk.at_eof and vim.api.nvim_buf_line_count(bufnr) or (new_start - 1)
    vim.api.nvim_buf_set_lines(bufnr, insert_at, insert_at, false, old_lines)
  else
    vim.api.nvim_buf_set_lines(bufnr, new_start - 1, new_start - 1 + new_count, false, old_lines)
  end
  return true
end

--- Clear in-memory cache (for testing / reload)
function M.clear_memory_cache()
  mem_store = {}
end

return M
