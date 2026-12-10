local M = {}

function M.render(bufnr, ns_id, lnum, line, opts, win_w)
  if not opts.enabled then return end

  local len = #line
  if len < 3 then return end
  local fi = 1
  while fi <= len and (line:byte(fi) == 32 or line:byte(fi) == 9) do fi = fi + 1 end
  local fb = line:byte(fi)
  if fb ~= 45 and fb ~= 42 and fb ~= 95 then return end -- '-', '*', '_'

  -- Match horizontal rule: ^%s*([%-%*_])%s*%1%s*%1[%s%-%*_]*$
  if line:match("^%s*%-%s*%-%s*%-[%s%-]*$")
    or line:match("^%s*%*%s*%*%s*%*[%s%*]*$")
    or line:match("^%s*_%s*_%s*_[%s_]*$") then

    local hl = opts.hl or "SuperMarkdownDivider"
    local width = 70
    if win_w and win_w > 0 then
      width = math.max(40, win_w - 10)
    else
      local win = vim.fn.bufwinid(bufnr)
      if win and win ~= -1 then
        width = math.max(40, vim.api.nvim_win_get_width(win) - 10)
      end
    end

    local divider_line = string.rep(opts.char, width)

    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, 0, {
      end_col = #line,
      conceal = "",
      virt_text = {
        { divider_line, hl },
      },
      virt_text_pos = "overlay",
      priority = 100,
    })
  end
end

return M
