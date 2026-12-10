local M = {}

local function get_code_spans(line)
  local spans = {}
  local len = #line
  local i = 1
  while i <= len do
    local ch = line:sub(i, i)
    if ch == "\\" then
      i = i + 2
    elseif ch == "`" then
      local ticks = 1
      while i + ticks <= len and line:sub(i + ticks, i + ticks) == "`" do
        ticks = ticks + 1
      end
      if ticks >= 3 then
        i = i + ticks
      else
        local close_start, close_end = line:find(string.rep("`", ticks), i + ticks, true)
        if close_start then
          table.insert(spans, { i, close_end })
          i = close_end + 1
        else
          i = i + ticks
        end
      end
    else
      i = i + 1
    end
  end
  return spans
end

local function in_code_span(pos, spans)
  for _, sp in ipairs(spans) do
    if pos >= sp[1] and pos <= sp[2] then
      return true
    end
  end
  return false
end

function M.render(bufnr, ns_id, lnum, line, opts)
  if not opts.enabled then return end

  local icon = opts.icon or "󰌹 "
  local hl = opts.hl or "SuperMarkdownLink"
  local code_spans = line:find("`", 1, true) and get_code_spans(line) or nil

  local search_pos = 1
  while true do
    local s_start, s_end, link_text, link_url = line:find("%[([^%]]+)%]%(([^%)]+)%)", search_pos)
    if not s_start then break end

    -- Skip links inside inline backtick code spans and markdown images ![alt](url)
    local is_image = (s_start > 1 and line:sub(s_start - 1, s_start - 1) == "!")
    local is_in_code = code_spans ~= nil and in_code_span(s_start, code_spans)

    if not is_image and not is_in_code then
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, s_start - 1, {
        end_col = s_start,
        conceal = "",
        virt_text = {
          { icon, hl },
        },
        virt_text_pos = "inline",
        priority = 90,
      })

      -- Conceal ](url)
      local url_start = s_start + #link_text + 1
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, url_start - 1, {
        end_col = s_end,
        conceal = "",
        priority = 90,
      })
    end

    search_pos = s_end + 1
  end
end

return M
