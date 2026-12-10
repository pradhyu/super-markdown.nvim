local M = {}

M.PATTERNS = {
  { hint = "certainly", pattern = "%f[%a][Cc]ertainly[!,%.]?%f[%A]", label = "Conversational filler ('Certainly!')" },
  { hint = "language model", pattern = "%f[%a][Aa]s an [Aa][Ii] language model%f[%A]", label = "AI disclaimer ('As an AI language model')" },
  { hint = "without further ado", pattern = "%f[%a][Ww]ithout further ado%f[%A]", label = "Boilerplate preamble ('Without further ado')" },
  { hint = "dive in", pattern = "%f[%a][Ll]et'?s dive in[!]?%f[%A]", label = "Conversational filler ('Let's dive in')" },
  { hint = "break this down", pattern = "%f[%a][Ll]et'?s break this down[!]?%f[%A]", label = "Conversational filler ('Let's break this down')" },
  { hint = "here is the ", pattern = "%f[%a][Hh]ere is the [^:\n]+:", label = "Generic presentation preamble ('Here is the...:')" },
  { hint = "important to note", pattern = "%f[%a][Ii]t is important to note that%f[%A]", label = "Filler phrase ('It is important to note that')" },
  { hint = "worth noting", pattern = "%f[%a][Ii]t'?s worth noting that%f[%A]", label = "Filler phrase ('It's worth noting that')" },
  { hint = "mentioned previously", pattern = "%f[%a][Aa]s mentioned previously%f[%A]", label = "Redundant repetition ('As mentioned previously')" },
  { hint = "mentioned above", pattern = "%f[%a][Aa]s mentioned above%f[%A]", label = "Redundant repetition ('As mentioned above')" },
  { hint = "feel free to", pattern = "%f[%a][Ff]eel free to%f[%A]", label = "Chatbot politeness ('Feel free to...')" },
  { hint = "hope this helps", pattern = "%f[%a][Hh]ope this helps[!]?%f[%A]", label = "Chatbot sign-off ('Hope this helps!')" },
  { hint = "let me know if", pattern = "%f[%a][Ll]et me know if you%f[%A]", label = "Chatbot sign-off ('Let me know if you need...')" },
  { hint = "in this section", pattern = "%f[%a][Ii]n this section,? we will%f[%A]", label = "Passive intro fluff ('In this section we will...')" },
}

--- Fast pre-filtered matcher: lowercases line once and checks plain substring hints before Lua regexes.
--- @param line string
--- @return number|nil s, number|nil e, table|nil rule
function M.match_line(line)
  if #line < 9 then return nil, nil, nil end
  local lower = line:lower()
  for i = 1, #M.PATTERNS do
    local rule = M.PATTERNS[i]
    if lower:find(rule.hint, 1, true) then
      local s, e = line:find(rule.pattern)
      if s then
        return s, e, rule
      end
    end
  end
  return nil, nil, nil
end

--- Render AI fluff decorations on a line
--- @param bufnr number
--- @param ns_id number
--- @param lnum number (0-indexed)
--- @param line string
--- @param opts table|nil
--- @return boolean matched
function M.render(bufnr, ns_id, lnum, line, opts)
  if opts and opts.enabled == false then return false end

  local s, e = M.match_line(line)
  if s then
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, s - 1, {
      end_col = e,
      hl_group = "SuperMarkdownAiFluff",
      virt_text = { { " 󰚩 AI Fluff", "SuperMarkdownAiFluffBadge" } },
      virt_text_pos = "eol",
      priority = 92,
    })
    return true
  end

  return false
end

--- Find all lines containing AI fluff in a buffer
--- @param bufnr? number
--- @return table[] fluff_items { lnum, line, label }
function M.find_fluff(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local results = {}
  local in_fence = false

  for idx, l in ipairs(lines) do
    if l:match("^%s*```") or l:match("^%s*~~~") then
      in_fence = not in_fence
    elseif not in_fence then
      local s, e, rule = M.match_line(l)
      if s and rule then
        table.insert(results, {
          lnum = idx,
          line = l,
          start_col = s - 1,
          end_col = e,
          label = rule.label,
        })
      end
    end
  end

  return results
end

return M
