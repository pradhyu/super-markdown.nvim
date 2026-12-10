local M = {}

M.RULES = {
  -- 1. Destructive commands
  {
    hint = "rm ",
    pattern = "rm%s+%-[rf]*f[rf]*%s+",
    kind = "destructive",
    label = "Destructive recursive delete ('rm -rf')",
    badge = "󰳦 DESTRUCTIVE OP",
    hl = "SuperMarkdownRiskHigh",
  },
  {
    hint = "drop",
    pattern = "[Dd][Rr][Oo][Pp]%s+[Tt][Aa][Bb][Ll][Ee]",
    kind = "destructive",
    label = "Destructive table drop ('DROP TABLE')",
    badge = "󰳦 DESTRUCTIVE OP",
    hl = "SuperMarkdownRiskHigh",
  },
  {
    hint = "drop",
    pattern = "[Dd][Rr][Oo][Pp]%s+[Dd][Aa][Tt][Aa][Bb][Aa][Ss][Ee]",
    kind = "destructive",
    label = "Destructive database drop ('DROP DATABASE')",
    badge = "󰳦 DESTRUCTIVE OP",
    hl = "SuperMarkdownRiskHigh",
  },
  {
    hint = "truncate",
    pattern = "[Tt][Rr][Uu][Nn][Cc][Aa][Tt][Ee]%s+[%w_]+",
    kind = "destructive",
    label = "Destructive truncate operation ('TRUNCATE')",
    badge = "󰳦 DESTRUCTIVE OP",
    hl = "SuperMarkdownRiskHigh",
  },
  {
    hint = "force",
    pattern = "git%s+push%s+.*%-%-force",
    kind = "destructive",
    label = "Destructive force push ('git push --force')",
    badge = "󰳦 DESTRUCTIVE OP",
    hl = "SuperMarkdownRiskHigh",
  },
  {
    hint = "hard",
    pattern = "git%s+reset%s+%-%-hard",
    kind = "destructive",
    label = "Destructive hard reset ('git reset --hard')",
    badge = "󰳦 DESTRUCTIVE OP",
    hl = "SuperMarkdownRiskHigh",
  },
  {
    hint = "-9",
    pattern = "kill%s+%-9",
    kind = "destructive",
    label = "Unconditional SIGKILL ('kill -9')",
    badge = "󰳦 DESTRUCTIVE OP",
    hl = "SuperMarkdownRiskHigh",
  },

  -- 2. Security sensitive
  {
    hint = "777",
    pattern = "chmod%s+777",
    kind = "security",
    label = "Insecure broad permissions ('chmod 777')",
    badge = "󰌾 SECURITY SENSITIVE",
    hl = "SuperMarkdownRiskSec",
  },
  {
    hint = "password",
    pattern = "password%s*[:=]%s*['\"][^'\"]+['\"]",
    kind = "security",
    label = "Hardcoded password or secret detected",
    badge = "󰌾 HARDCODED SECRET",
    hl = "SuperMarkdownRiskSec",
  },
  {
    hint = "api_key",
    pattern = "api_key%s*[:=]%s*['\"][^'\"]+['\"]",
    kind = "security",
    label = "Hardcoded API key detected",
    badge = "󰌾 HARDCODED SECRET",
    hl = "SuperMarkdownRiskSec",
  },
  {
    hint = "secret",
    pattern = "secret%s*[:=]%s*['\"][^'\"]+['\"]",
    kind = "security",
    label = "Hardcoded secret detected",
    badge = "󰌾 HARDCODED SECRET",
    hl = "SuperMarkdownRiskSec",
  },
  {
    hint = "token",
    pattern = "token%s*[:=]%s*['\"][^'\"]+['\"]",
    kind = "security",
    label = "Hardcoded token detected",
    badge = "󰌾 HARDCODED SECRET",
    hl = "SuperMarkdownRiskSec",
  },
  {
    hint = "disable",
    pattern = "disable%s+auth",
    kind = "security",
    label = "Authentication bypass / disabled auth",
    badge = "󰌾 SECURITY RISK",
    hl = "SuperMarkdownRiskSec",
  },
  {
    hint = "unauthenticated",
    pattern = "unauthenticated",
    kind = "security",
    label = "Unauthenticated access vector",
    badge = "󰌾 SECURITY RISK",
    hl = "SuperMarkdownRiskSec",
  },
  {
    hint = "verify",
    pattern = "verify%s*=%s*[Ff]alse",
    kind = "security",
    label = "TLS certificate validation disabled ('verify=False')",
    badge = "󰌾 INSECURE TLS",
    hl = "SuperMarkdownRiskSec",
  },
  {
    hint = "no-check-certificate",
    pattern = "%-%-no%-check%-certificate",
    kind = "security",
    label = "TLS validation bypass ('--no-check-certificate')",
    badge = "󰌾 INSECURE TLS",
    hl = "SuperMarkdownRiskSec",
  },

  -- 3. Breaking changes & migrations
  {
    hint = "breaking",
    pattern = "BREAKING%s+CHANGE",
    kind = "breaking",
    label = "Breaking change declared",
    badge = "󰀦 BREAKING CHANGE",
    hl = "SuperMarkdownRiskHigh",
  },
  {
    hint = "breaking:",
    pattern = "BREAKING:",
    kind = "breaking",
    label = "Breaking change declared",
    badge = "󰀦 BREAKING CHANGE",
    hl = "SuperMarkdownRiskHigh",
  },
  {
    hint = "backward",
    pattern = "backward%s+incompatible",
    kind = "breaking",
    label = "Backward-incompatible change",
    badge = "󰀦 BREAKING CHANGE",
    hl = "SuperMarkdownRiskHigh",
  },
  {
    hint = "migration",
    pattern = "schema%s+migration",
    kind = "migration",
    label = "Database or schema migration",
    badge = "󰆼 SCHEMA MIGRATION",
    hl = "SuperMarkdownRiskSec",
  },
}

--- Fast pre-filtered matcher: lowercases line once and checks plain substring hints before Lua patterns.
--- @param line string
--- @return number|nil s, number|nil e, table|nil rule
function M.match_line(line)
  if #line < 6 then return nil, nil, nil end
  local lower = line:lower()
  for i = 1, #M.RULES do
    local rule = M.RULES[i]
    if lower:find(rule.hint, 1, true) then
      local s, e = line:find(rule.pattern)
      if s then
        return s, e, rule
      end
    end
  end
  return nil, nil, nil
end

--- Render risk badges and indicators on a line
--- @param bufnr number
--- @param ns_id number
--- @param lnum number (0-indexed)
--- @param line string
--- @param opts table|nil
--- @return boolean matched
function M.render(bufnr, ns_id, lnum, line, opts)
  if opts and opts.enabled == false then return false end

  local s, e, rule = M.match_line(line)
  if s and rule then
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, s - 1, {
      end_col = e,
      hl_group = rule.hl,
      virt_text = { { "  " .. rule.badge, rule.hl } },
      virt_text_pos = "eol",
      priority = 106,
    })
    return true
  end

  return false
end

--- Find all risks in a buffer for linter, navigation, and HUD
--- @param bufnr? number
--- @return table[] risks { lnum, line, kind, label, badge, hl }
function M.find_risks(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local results = {}

  for idx, l in ipairs(lines) do
    local s, e, rule = M.match_line(l)
    if s and rule then
      table.insert(results, {
        lnum = idx,
        line = l,
        start_col = s - 1,
        end_col = e,
        kind = rule.kind,
        label = rule.label,
        badge = rule.badge,
        hl = rule.hl,
      })
    end
  end

  return results
end

return M
