local M = {}

local cb_glyph_cache = {}
local function is_single_glyph(glyph)
  local c = cb_glyph_cache[glyph]
  if c ~= nil then return c end
  local ok = vim.fn.strchars(glyph) == 1 and vim.fn.strdisplaywidth(glyph) <= 2
  cb_glyph_cache[glyph] = ok
  return ok
end

function M.render(bufnr, ns_id, lnum, line, opts)
  if not opts or not opts.enabled then return false end

  -- Fast O(1) first-non-space-byte gate
  local len = #line
  if len < 5 then return false end
  local fi = 1
  while fi <= len and (line:byte(fi) == 32 or line:byte(fi) == 9) do fi = fi + 1 end
  local fb = line:byte(fi)
  if fb ~= 45 and fb ~= 42 and fb ~= 43 then return false end

  -- 1. Task Checkbox: ^(%s*)([%-%*%+]%s+)%[([ xX%-%/%!%?])%](.*)$
  -- Only valid checkbox markers followed by whitespace or end-of-line (never links like `- [A](url)` or `- [1] Item`).
  local indent, bullet_part, mark, rest = line:match("^(%s*)([%-%*%+]%s+)%[([ xX%-%/%!%?])%](.*)$")
  if indent and bullet_part and mark and (rest == "" or rest:match("^%s") ~= nil) then
    local icon_info = opts.icons.unchecked
    local m = mark:lower()

    if m == "x" then
      icon_info = opts.icons.checked
    elseif m == "-" then
      icon_info = opts.icons.canceled
    elseif m == "/" then
      icon_info = opts.icons.progress
    elseif m == "!" then
      icon_info = opts.icons.important
    elseif m == "?" then
      icon_info = opts.icons.question
    end

    -- Render indent guides for nested task checkboxes
    if #indent >= 2 then
      for i = 0, #indent - 2, 2 do
        if indent:byte(i + 1) == 32 then
          pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, i, {
            end_col = i + 1,
            conceal = "│",
            hl_group = "SuperMarkdownIndentGuide",
            priority = 105,
          })
        end
      end
    end

    local start_col = #indent
    local end_col = #indent + #bullet_part + 3 -- conceal "- [x]" cleanly
    local cb_glyph = (icon_info.icon or "󰄱"):gsub("%s+$", "")

    if is_single_glyph(cb_glyph) then
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, start_col, {
        end_col = end_col,
        conceal = cb_glyph,
        hl_group = icon_info.hl,
        priority = 110,
      })
    else
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, start_col, {
        end_col = end_col,
        conceal = "",
        virt_text = {
          { icon_info.icon, icon_info.hl },
        },
        virt_text_pos = "inline",
        priority = 110,
      })
    end

    if m == "-" and end_col < #line then
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, end_col, {
        end_col = #line,
        hl_group = "SuperMarkdownCheckboxCanceled",
        priority = 95,
      })
    end
    return true
  end

  return false
end

return M
