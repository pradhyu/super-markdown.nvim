local M = {}

local BDD_KEYWORDS = {
  { key = "Given", byte = 71, icon = "󰄱 Given ", hl = "SuperMarkdownBddGiven" },
  { key = "When",  byte = 87, icon = "󰄱 When ",  hl = "SuperMarkdownBddWhen" },
  { key = "Then",  byte = 84, icon = "󰄵 Then ",  hl = "SuperMarkdownBddThen" },
  { key = "And",   byte = 65, icon = "  ↳ And ", hl = "SuperMarkdownBddAnd" },
  { key = "But",   byte = 66, icon = "  ↳ But ", hl = "SuperMarkdownBddAnd" },
}

local BDD_START_BYTES = { [71] = true, [87] = true, [84] = true, [65] = true, [66] = true }

--- Render BDD keywords and Acceptance Criteria badges on a line
--- @param bufnr number
--- @param ns_id number
--- @param lnum number (0-indexed)
--- @param line string
--- @param opts table|nil
--- @return boolean matched
function M.render(bufnr, ns_id, lnum, line, opts)
  if opts and opts.enabled == false then return false end
  local len = #line
  if len < 4 then return false end

  -- 1. Scenario / Acceptance Criteria header line (fast plain-substring gate before regex)
  local has_colon = line:find(":", 1, true) ~= nil
  if has_colon then
    if line:find("cenario", 1, true) then
      local scen_match = line:match("^%s*#*%s*([Ss]cenario[^:]-:)%s*(.*)$")
      if scen_match then
        local s, e = line:find(scen_match, 1, true)
        if s then
          local next_ch = line:sub(e + 1, e + 1)
          local trail = (next_ch == "" or next_ch == " " or next_ch == "\t") and "" or " "
          pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, s - 1, {
            end_col = e,
            conceal = "",
            virt_text = { { "󰈙 " .. scen_match .. trail, "SuperMarkdownH3" } },
            virt_text_pos = "inline",
            priority = 98,
          })
          return true
        end
      end
    end

    if line:find("cceptance", 1, true) then
      local ac_header = line:match("^%s*#*%s*([Aa]cceptance%s+[Cc]riteria%s*:)%s*(.*)$")
      if ac_header then
        local s, e = line:find(ac_header, 1, true)
        if s then
          local next_ch = line:sub(e + 1, e + 1)
          local trail = (next_ch == "" or next_ch == " " or next_ch == "\t") and "" or " "
          pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, s - 1, {
            end_col = e,
            conceal = "",
            virt_text = { { "󰄵 " .. ac_header .. trail, "SuperMarkdownH2" } },
            virt_text_pos = "inline",
            priority = 98,
          })
          return true
        end
      end
    end
  end

  -- 2. Given / When / Then / And / But step lines (fast byte-level prefix scan)
  local i = 1
  while i <= len and (line:byte(i) == 32 or line:byte(i) == 9) do i = i + 1 end
  local b = line:byte(i)
  if b == 45 or b == 42 or b == 43 then -- '-', '*', '+'
    i = i + 1
    while i <= len and (line:byte(i) == 32 or line:byte(i) == 9) do i = i + 1 end
    b = line:byte(i)
  end
  if b and BDD_START_BYTES[b] then
    for idx = 1, #BDD_KEYWORDS do
      local item = BDD_KEYWORDS[idx]
      if item.byte == b then
        local kw = item.key
        local kw_len = #kw
        if line:sub(i, i + kw_len - 1) == kw then
          local after = line:byte(i + kw_len)
          if (after == 32 or after == 9) and (i + kw_len) < len then
            pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, i - 1, {
              end_col = i + kw_len,
              conceal = "",
              virt_text = { { item.icon, item.hl } },
              virt_text_pos = "inline",
              priority = 98,
            })
            return true
          end
        end
      end
    end
  end

  -- 3. Acceptance criteria code IDs: e.g. AC-01, AC-12 (fast plain-substring gate)
  if line:find("AC-", 1, true) then
    local ac_s, ac_e, ac_id = line:find("%f[%a](AC%-%d+)%f[%A]")
    if ac_s and ac_id then
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, ac_s - 1, {
        end_col = ac_e,
        hl_group = "SuperMarkdownSpecReqId",
        priority = 100,
      })
    end
  end

  return false
end

--- Find all BDD scenarios and acceptance criteria in a buffer
--- @param bufnr? number
--- @return table[] scenarios { lnum, line, text, kind }
function M.find_scenarios(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local results = {}
  local in_fence = false

  for idx, l in ipairs(lines) do
    if l:match("^%s*```") or l:match("^%s*~~~") then
      in_fence = not in_fence
    elseif not in_fence then
      if l:match("^%s*#*%s*[Ss]cenario") then
        table.insert(results, { lnum = idx, line = l, kind = "scenario", text = vim.trim(l) })
      elseif l:match("%f[%a]AC%-%d+") then
        table.insert(results, { lnum = idx, line = l, kind = "ac", text = vim.trim(l) })
      elseif l:match("^%s*[%-%*%+]?%s*[Gg]iven%s") then
        table.insert(results, { lnum = idx, line = l, kind = "bdd_step", text = vim.trim(l) })
      end
    end
  end

  return results
end

return M
