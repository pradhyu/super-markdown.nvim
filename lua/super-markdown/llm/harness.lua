local config = require("super-markdown.config")
local analyzer = require("super-markdown.spec.analyzer")
local llm = require("super-markdown.llm")

local M = {}

local function get_opts()
  return (config.options and config.options.harness) or {}
end

--- Detect a sibling tmux pane in the current window (if running inside tmux)
--- @param preferred string|nil
--- @return string|nil pane_id
local function resolve_tmux_target(preferred)
  if preferred and preferred ~= "" then
    return preferred
  end
  if not (vim.env.TMUX and vim.env.TMUX ~= "") or vim.fn.executable("tmux") ~= 1 then
    return nil
  end
  local cur_pane = vim.env.TMUX_PANE or ""
  local out = vim.fn.system({ "tmux", "list-panes", "-F", "#{pane_id} #{pane_current_command}" })
  if vim.v.shell_error ~= 0 or not out then
    return nil
  end
  local fallback = nil
  for _, line in ipairs(vim.split(out, "\n", { trimempty = true })) do
    local pid, cmd = line:match("^(%%%d+)%s*(.*)$")
    if pid and pid ~= cur_pane then
      local lcmd = (cmd or ""):lower()
      if lcmd:find("claude", 1, true) or lcmd:find("codex", 1, true) or lcmd:find("agy", 1, true) or lcmd:find("aider", 1, true) or lcmd:find("node", 1, true) then
        return pid
      end
      fallback = fallback or pid
    end
  end
  return fallback
end

--- Find an active Neovim terminal channel (for `terminal` transport)
--- @param match_pat string|nil
--- @return number|nil chan_id, number|nil term_buf
local function resolve_nvim_terminal(match_pat)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buftype == "terminal" then
      local name = vim.api.nvim_buf_get_name(buf)
      local chan = vim.bo[buf].channel
      if chan and chan > 0 then
        if not match_pat or match_pat == "" or name:lower():find(match_pat:lower(), 1, true) then
          return chan, buf
        end
      end
    end
  end
  return nil, nil
end

--- Dispatch a prompt payload directly to the configured AI harness (REQ-09)
--- Supports: callback | cli | tmux | terminal | clipboard | auto
--- @param prompt string
--- @param meta table|nil { file?, start_line?, end_line?, section?, instruction?, kind? }
--- @return boolean ok, string transport_used, string|nil err
function M.dispatch(prompt, meta)
  if not prompt or vim.trim(prompt) == "" then
    return false, "none", "Empty prompt"
  end
  meta = meta or {}
  local opts = get_opts()
  local mode = opts.transport or "auto"
  local auto_enter = opts.auto_enter ~= false

  -- Auto-snapshot review checkpoint before AI edits so subsequent diff isolates AI's new round
  local diff_cfg = (config.options and config.options.diff) or {}
  if diff_cfg.auto_checkpoint_on_dispatch ~= false then
    pcall(function()
      local target_buf = meta.bufnr or vim.api.nvim_get_current_buf()
      if target_buf and vim.api.nvim_buf_is_valid(target_buf) then
        local cp = require("super-markdown.spec.checkpoint")
        cp.set_checkpoint(target_buf, { silent = true })
      end
    end)
  end

  local payload = {
    prompt = prompt,
    file = meta.file,
    start_line = meta.start_line,
    end_line = meta.end_line,
    section = meta.section,
    instruction = meta.instruction,
    kind = meta.kind or "edit_request",
  }

  -- 1. Custom Lua callback transport
  if (mode == "callback" or mode == "auto") and type(opts.callback) == "function" then
    local ok, err = pcall(opts.callback, payload)
    if ok then
      vim.notify("SuperMarkdown Harness: Dispatched via custom callback 󰚩", vim.log.levels.INFO)
      return true, "callback", nil
    elseif mode == "callback" then
      return false, "callback", tostring(err)
    end
  end

  -- 2. CLI command transport (e.g. { "agy", ... } or { "claude", "-p" })
  if (mode == "cli" or mode == "auto") and type(opts.cli_cmd) == "table" and #opts.cli_cmd > 0 then
    local bin = vim.fn.expand(tostring(opts.cli_cmd[1]))
    if vim.fn.executable(bin) == 1 then
      local cmd = vim.deepcopy(opts.cli_cmd)
      cmd[1] = bin
      local ok_sys, err_sys = pcall(vim.system, cmd, { stdin = prompt }, function(obj)
        vim.schedule(function()
          if obj.code == 0 then
            vim.notify("SuperMarkdown Harness: CLI agent completed request 󰄵", vim.log.levels.INFO)
          else
            vim.notify("SuperMarkdown Harness: CLI exited with code " .. tostring(obj.code), vim.log.levels.WARN)
          end
        end)
      end)
      if ok_sys then
        vim.notify("SuperMarkdown Harness: Sent to CLI (" .. bin .. ") 󰚩", vim.log.levels.INFO)
        return true, "cli", nil
      elseif mode == "cli" then
        return false, "cli", tostring(err_sys)
      end
    elseif mode == "cli" then
      return false, "cli", "CLI executable not found: " .. bin
    end
  end

  -- 3. tmux pane transport (safe multiline load-buffer + paste-buffer)
  if mode == "tmux" or mode == "auto" then
    local target = resolve_tmux_target(opts.tmux_target)
    if target then
      local tmp = vim.fn.tempname()
      local f = io.open(tmp, "w")
      if f then
        f:write(prompt)
        f:close()
        vim.fn.system({ "tmux", "load-buffer", tmp })
        local paste_ok = (vim.v.shell_error == 0)
        if paste_ok then
          vim.fn.system({ "tmux", "paste-buffer", "-t", target, "-d" })
          paste_ok = (vim.v.shell_error == 0)
        end
        pcall(os.remove, tmp)
        if paste_ok then
          if auto_enter then
            vim.fn.system({ "tmux", "send-keys", "-t", target, "Enter" })
          end
          vim.notify("SuperMarkdown Harness: Sent to tmux pane " .. target .. " 󰚩", vim.log.levels.INFO)
          return true, "tmux", nil
        end
      end
      if mode == "tmux" then
        return false, "tmux", "Failed to paste into tmux pane " .. tostring(target)
      end
    elseif mode == "tmux" then
      return false, "tmux", "No tmux target pane found"
    end
  end

  -- 4. Active Neovim terminal job transport
  if mode == "terminal" or mode == "auto" then
    local chan = resolve_nvim_terminal(opts.terminal_match)
    if chan then
      local ok = pcall(vim.api.nvim_chan_send, chan, prompt .. (auto_enter and "\n" or ""))
      if ok then
        vim.notify("SuperMarkdown Harness: Sent to Neovim terminal job 󰚩", vim.log.levels.INFO)
        return true, "terminal", nil
      elseif mode == "terminal" then
        return false, "terminal", "Failed to send to terminal channel"
      end
    elseif mode == "terminal" then
      return false, "terminal", "No active Neovim terminal buffer found"
    end
  end

  -- 5. Universal clipboard fallback
  llm.copy_to_clipboard(prompt)
  vim.notify("SuperMarkdown Harness: Copied targeted directive to clipboard (no live tmux/CLI harness detected) 󰆏", vim.log.levels.INFO)
  return true, "clipboard", nil
end

--- Build a surgical, file+line-anchored edit prompt for an AI harness (REQ-09)
--- @param bufnr number
--- @param start_line number 1-indexed inclusive
--- @param end_line number 1-indexed inclusive
--- @param instruction string
--- @return string prompt, table meta
function M.build_change_prompt(bufnr, start_line, end_line, instruction)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local all_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local s = math.max(1, math.min(#all_lines, start_line or 1))
  local e = math.max(s, math.min(#all_lines, end_line or s))

  local buf_name = vim.api.nvim_buf_get_name(bufnr)
  local rel_path = (buf_name ~= "") and vim.fn.fnamemodify(buf_name, ":.") or "[unsaved buffer]"
  local sec = analyzer.get_section_at(bufnr, s)
  local sec_title = (sec and sec.title) or "Document"

  local snippet = {}
  for i = s, e do
    table.insert(snippet, string.format("%d | %s", i, all_lines[i] or ""))
  end

  local lines = {
    string.format("Update `%s` (lines %d-%d, section `%s`):", rel_path, s, e, sec_title),
    "",
    "**Human Directive:** " .. vim.trim(instruction or ""),
    "",
    "**Current Target Content:**",
    "```markdown",
    table.concat(snippet, "\n"),
    "```",
    "",
    "Constraints: Only modify the targeted section/lines needed to satisfy the directive. Keep all other sections untouched.",
  }

  local meta = {
    file = rel_path,
    start_line = s,
    end_line = e,
    section = sec_title,
    instruction = vim.trim(instruction or ""),
    kind = "targeted_edit",
  }
  return table.concat(lines, "\n"), meta
end

--- Dispatch a targeted change request for a specific line range directly to the AI harness
--- @param bufnr number|nil
--- @param start_line number
--- @param end_line number
--- @param instruction string
--- @return boolean ok, string transport
function M.ask_change(bufnr, start_line, end_line, instruction)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not instruction or vim.trim(instruction) == "" then
    return false, "none"
  end
  local prompt, meta = M.build_change_prompt(bufnr, start_line, end_line, instruction)
  local ok, transport = M.dispatch(prompt, meta)
  return ok, transport
end

--- Prompt the human for a 1-line edit directive on visual selection, diff hunk, or current section
--- @param bufnr number|nil
--- @param opts table|nil { start_line?, end_line?, instruction? }
function M.prompt_change(bufnr, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}

  local s_line, e_line = opts.start_line, opts.end_line
  if not s_line then
    local mode = vim.fn.mode()
    if mode == "v" or mode == "V" or mode == "\22" then
      local p1 = vim.fn.line("v")
      local p2 = vim.fn.line(".")
      s_line = math.min(p1, p2)
      e_line = math.max(p1, p2)
      -- Leave visual mode cleanly
      pcall(vim.api.nvim_feedkeys, vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "n", false)
    else
      local cur = vim.api.nvim_win_get_cursor(0)[1]
      local ok_df, diff_mod = pcall(require, "super-markdown.spec.diff")
      local hunk = ok_df and diff_mod.get_hunk_at and diff_mod.get_hunk_at(bufnr, cur) or nil
      local h_start = hunk and (hunk.start_line or hunk.new_start)
      if h_start and (hunk.new_count or 0) > 0 then
        s_line = h_start
        e_line = hunk.end_line or (h_start + hunk.new_count - 1)
      else
        local sec = analyzer.get_section_at(bufnr, cur)
        if sec then
          s_line = sec.lnum
          e_line = sec.end_lnum
        else
          s_line = cur
          e_line = cur
        end
      end
    end
  end

  if opts.instruction and vim.trim(opts.instruction) ~= "" then
    return M.ask_change(bufnr, s_line, e_line, opts.instruction)
  end

  local buf_name = vim.api.nvim_buf_get_name(bufnr)
  local rel = (buf_name ~= "") and vim.fn.fnamemodify(buf_name, ":t") or "buffer"
  vim.ui.input({
    prompt = string.format("󰚩 Ask AI Harness to change (%s:L%d-L%d): ", rel, s_line, e_line),
  }, function(input)
    if input and vim.trim(input) ~= "" then
      M.ask_change(bufnr, s_line, e_line, input)
    end
  end)
end

--- Collect all pending inline review directives ([?], REJECTED, REVIEW) and dispatch directly to harness (REQ-09)
--- @param bufnr number|nil
--- @return boolean ok, string transport, number directive_count
function M.send_pending_directives(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false, "none", 0
  end

  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local buf_name = vim.api.nvim_buf_get_name(bufnr)
  local rel_path = (buf_name ~= "") and vim.fn.fnamemodify(buf_name, ":.") or "[unsaved buffer]"
  local directives = {}

  for lnum, line in ipairs(lines) do
    local q = line:match("^%s*>%s*%[!QUESTION%]%s*(.+)$")
    local rej = line:match("^%s*>%s*%[!REJECTED%]%s*(.+)$")
    local rev = line:match("^%s*>%s*%[!REVIEW%]%s*(.+)$")
    local q_task = line:match("^%s*[-*]%s*%[%?%]%s*(.+)$")
    local body = q or rej or rev or q_task
    if body then
      local kind = q and "QUESTION" or (rej and "REJECTED" or (rev and "REVIEW" or "OPEN_QUESTION"))
      local sec = analyzer.get_section_at(bufnr, lnum)
      table.insert(directives, {
        lnum = lnum,
        kind = kind,
        section = (sec and sec.title) or "Document",
        text = vim.trim(body),
      })
    end
  end

  if #directives == 0 then
    vim.notify("SuperMarkdown Harness: No pending review directives ([?], REJECTED, REVIEW) found.", vim.log.levels.INFO)
    return false, "none", 0
  end

  local out = {
    string.format("Address the following %d human review directive(s) in `%s`:", #directives, rel_path),
    "",
  }
  for idx, d in ipairs(directives) do
    table.insert(out, string.format("%d. **[%s]** `%s:L%d` (Section: `%s`): %s", idx, d.kind, rel_path, d.lnum, d.section, d.text))
  end
  table.insert(out, "")
  table.insert(out, "Only edit the sections referenced above. Leave all other sections unchanged.")

  local prompt = table.concat(out, "\n")
  local ok, transport = M.dispatch(prompt, {
    file = rel_path,
    kind = "review_directives",
    count = #directives,
  })
  return ok, transport, #directives
end

return M
