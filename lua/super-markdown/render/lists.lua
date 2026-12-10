local M = {}

local BULLET_ICONS = { "● ", "○ ", "▪ ", "▫ " }
local single_cell_cache = {}

local function is_single_cell(glyph)
  local cached = single_cell_cache[glyph]
  if cached ~= nil then return cached end
  local ok = vim.fn.strchars(glyph) == 1 and vim.fn.strdisplaywidth(glyph) == 1
  single_cell_cache[glyph] = ok
  return ok
end

local function is_horizontal_rule(line)
  return line:match("^%s*%-%s*%-%s*%-[%s%-]*$") ~= nil
    or line:match("^%s*%*%s*%*%s*%*[%s%*]*$") ~= nil
    or line:match("^%s*_%s*_%s*_[%s_]*$") ~= nil
end

local function is_checkbox_rest(rest)
  if not rest then return false end
  if rest:byte(1) ~= 91 then return false end -- '['
  local mark, after = rest:match("^%[([ xX%-%/%!%?])%](.*)$")
  return mark ~= nil and (after == "" or after:match("^%s") ~= nil)
end

local function compute_depth(indent)
  if not indent:find("\t", 1, true) then
    return math.floor(#indent / 2)
  end
  local expanded = indent:gsub("\t", "  ")
  return math.floor(#expanded / 2)
end

local function render_indent_guides(bufnr, ns_id, lnum, indent, opts)
  if #indent >= 2 and opts.indent_guides ~= false then
    for i = 0, #indent - 2, 2 do
      -- Only replace ASCII space bytes so tabs never collapse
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
end

--- Renders list hierarchy, bullets, ordered list numbering, indent guides, and key-value bold markers
function M.render(bufnr, ns_id, lnum, line, opts)
  if not opts or opts.enabled == false then return false end

  -- Fast O(1) first-non-space-byte gate: skip prose, headings, callouts, tables, blank lines immediately
  local len = #line
  if len < 2 then return false end
  local first_i = 1
  while first_i <= len do
    local b = line:byte(first_i)
    if b ~= 32 and b ~= 9 then break end
    first_i = first_i + 1
  end
  if first_i > len then return false end
  local fb = line:byte(first_i)
  local is_unordered_start = (fb == 45 or fb == 42 or fb == 43) -- '-', '*', '+'
  local is_digit_start = (fb >= 48 and fb <= 57)                -- '0'..'9'
  if not is_unordered_start and not is_digit_start then
    return false
  end

  -- 1. Check if line is an unordered list item: ^(%s*)([%-%*%+])(%s+)(.*)$
  if is_unordered_start then
    -- Skip horizontal rules like "- - -" or "* * *" (handled by divider.lua)
    if is_horizontal_rule(line) then return false end

    local u_indent, u_bullet, u_space, u_rest = line:match("^(%s*)([%-%*%+])(%s+)(.*)$")
    if u_indent and u_bullet and u_space then
      -- Check if it's a checkbox task (let checkboxes.lua handle task checkboxes)
      if is_checkbox_rest(u_rest) then
        return false
      end

      local depth = compute_depth(u_indent)
      local bullet_idx = (depth % #BULLET_ICONS) + 1
      local bullet_char = (opts.bullets and opts.bullets[bullet_idx]) or BULLET_ICONS[bullet_idx]
      local bullet_hl = (depth == 0) and "SuperMarkdownListBullet" or "SuperMarkdownListBulletSub"

      -- Render indent guides for nested items
      render_indent_guides(bufnr, ns_id, lnum, u_indent, opts)

      -- Replace raw bullet marker (- / * / +) with clean bullet icon.
      -- Prefer 1:1 single-cell conceal on the marker byte (leaving the trailing space intact)
      -- so column geometry is preserved, adjacent inline syntax / external overlays cannot eat
      -- the first two characters of bullet text, and raw markdown reveals cleanly in insert mode.
      local b_start = #u_indent
      local b_end = b_start + #u_bullet + #u_space
      local bullet_glyph = bullet_char:gsub("%s+$", "")

      if is_single_cell(bullet_glyph) then
        pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, b_start, {
          end_col = b_start + #u_bullet,
          conceal = bullet_glyph,
          hl_group = bullet_hl,
          priority = 110,
        })

        if u_space:byte(1) == 9 then
          -- Normalize tab immediately following bullet marker to a single space
          pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, b_start + #u_bullet, {
            end_col = b_end,
            conceal = " ",
            priority = 110,
          })
        elseif #u_space > 1 then
          -- Preserve the first space at b_start + 1 and conceal any extra spaces
          pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, b_start + #u_bullet + 1, {
            end_col = b_end,
            conceal = "",
            priority = 110,
          })
        end
      else
        pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, b_start, {
          end_col = b_end,
          conceal = "",
          virt_text = { { bullet_char, bullet_hl } },
          virt_text_pos = "inline",
          priority = 110,
        })
      end

      -- Check for Key-Value bullet pattern: - **Key**: Value or - **Key** - Value
      if opts.key_contrast ~= false and u_rest and u_rest:byte(1) == 42 then
        M.render_key_value(bufnr, ns_id, lnum, b_end, u_rest)
      end
      return true
    end
    return false
  end

  -- 2. Check if line is an ordered list item: ^(%s*)(%d+%.)(%s+)(.*)$
  local o_indent, o_num, o_space, o_rest = line:match("^(%s*)(%d+%.)(%s+)(.*)$")
  if o_indent and o_num and o_space then
    -- Render indent guides for nested items
    render_indent_guides(bufnr, ns_id, lnum, o_indent, opts)

    local num_start = #o_indent
    local num_end = num_start + #o_num
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, num_start, {
      end_col = num_end,
      hl_group = "SuperMarkdownListNumber",
      priority = 95,
    })

    -- Check for Key-Value pattern: 1. **Key**: Value
    if opts.key_contrast ~= false and o_rest and o_rest:byte(1) == 42 then
      local rest_start = num_end + #o_space
      M.render_key_value(bufnr, ns_id, lnum, rest_start, o_rest)
    end
    return true
  end

  return false
end

--- Highlight **Key**: or **Key** - patterns with clean contrast and concealed asterisks
function M.render_key_value(bufnr, ns_id, lnum, offset, text)
  -- Pattern: ^%*%*([^*]+)%*%*(%s*[:%-]%s*)
  local key, sep = text:match("^%*%*([^*]+)%*%*(%s*[:%-]%s*)")
  if key and sep then
    local open_ast_start = offset
    local open_ast_end = offset + 2
    local key_start = open_ast_end
    local key_end = key_start + #key
    local close_ast_start = key_end
    local close_ast_end = close_ast_start + 2
    local sep_start = close_ast_end
    local sep_end = sep_start + #sep

    -- Conceal opening **
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, open_ast_start, {
      end_col = open_ast_end,
      conceal = "",
      priority = 98,
    })

    -- Highlight key text
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, key_start, {
      end_col = key_end,
      hl_group = "SuperMarkdownListKey",
      priority = 98,
    })

    -- Conceal closing **
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, close_ast_start, {
      end_col = close_ast_end,
      conceal = "",
      priority = 98,
    })

    -- Subtle highlight for separator (: or -)
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, sep_start, {
      end_col = sep_end,
      hl_group = "SuperMarkdownListColon",
      priority = 95,
    })
  end
end

return M
