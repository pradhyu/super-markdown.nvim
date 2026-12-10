local analyzer = require("super-markdown.spec.analyzer")
local config = require("super-markdown.config")

local M = {}

local STATUS_HL = {
  APPROVED = { icon = "󰄵 ", hl = "SuperMarkdownCheckboxChecked" },
  IMPLEMENTED = { icon = "󰄵 ", hl = "SuperMarkdownCheckboxChecked" },
  VERIFIED = { icon = "󰄵 ", hl = "SuperMarkdownCheckboxChecked" },
  DRAFT = { icon = "󰏫 ", hl = "SuperMarkdownCheckboxProgress" },
  REVIEW = { icon = "󰋽 ", hl = "SuperMarkdownCheckboxQuestion" },
  IN_PROGRESS = { icon = "󰄰 ", hl = "SuperMarkdownCheckboxProgress" },
  DEPRECATED = { icon = "󰀦 ", hl = "SuperMarkdownCheckboxImportant" },
}

local REQ_PREFIXES = {
  REQ = true,
  FR = true,
  NFR = true,
  SEC = true,
  TC = true,
  UC = true,
  API = true,
}

function M.render(bufnr, ns_id, lnum, line, opts)
  if opts and opts.enabled == false then return end

  local has_colon = line:find(":", 1, true) ~= nil
  local has_at = line:find("@", 1, true) ~= nil
  local has_dash = line:find("-", 1, true) ~= nil

  -- 1. Document Status metadata line: e.g. `> **Document Status**: APPROVED` or `status: DRAFT`
  if has_colon and (line:find("[sS]tatus") ~= nil) then
    local _, _, st_val = line:find("^>%s*%*%*[^%*]*[sS]tatus[^%*]*%*%*%s*:%s*`?([%w_%-]+)`?")
    if not st_val then
      _, _, st_val = line:find("^%s*status%s*:%s*([%w_%-]+)%s*$")
    end
    if st_val then
      local st_upper = st_val:upper()
      local meta = STATUS_HL[st_upper] or { icon = "󰍔 ", hl = "SuperMarkdownH2" }
      local status_key = (config.options and config.options.keymaps and config.options.keymaps.spec_status) or "<leader>mSd"
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, 0, {
        virt_text = {
          { string.format("  %s%s  (press %s to cycle)", meta.icon, st_upper, status_key), meta.hl },
        },
        virt_text_pos = "eol",
        priority = 95,
      })
    end
  end

  -- 2. @impl: and @test: traceability tags (supports multiple tags per line)
  if has_at and has_colon then
    local eol_chunks = {}
    for _, role in ipairs({ "impl", "test" }) do
      local pat = "@" .. role .. "%s*:%s*([^%s,`%)%]]+)"
      local pos = 1
      while true do
        local s, e, target = line:find(pat, pos)
        if not s or not target then break end
        local resolved = analyzer.resolve_reference(target, bufnr)
        local exists = resolved and analyzer.is_file_readable(resolved)
        local hl = role == "test" and "SuperMarkdownSpecBadgeTest" or "SuperMarkdownSpecBadgeImpl"
        local status_text = exists and " 󰄵 linked" or " 󰀦 missing"
        local status_hl = exists and "SuperMarkdownCheckboxChecked" or "SuperMarkdownCalloutWarning"

        pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, s - 1, {
          end_col = e,
          hl_group = hl,
          priority = 105,
        })
        table.insert(eol_chunks, { status_text, status_hl })
        pos = e + 1
      end
    end
    if #eol_chunks > 0 then
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, 0, {
        virt_text = eol_chunks,
        virt_text_pos = "eol",
        priority = 92,
      })
    end
  end

  -- 3. Highlight Requirement IDs (REQ-01, FR-02, NFR-01, SEC-01, TC-01, UC-01, API-01)
  if has_dash then
    local search_pos = 1
    while true do
      local s, e, req_id = line:find("([A-Z][A-Z0-9]?[A-Z0-9]?%-%d+)", search_pos)
      if not s then break end
      local prefix = req_id:match("^([A-Z]+)%-")
      if prefix and REQ_PREFIXES[prefix] then
        pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, lnum, s - 1, {
          end_col = e,
          hl_group = "SuperMarkdownSpecReqId",
          priority = 105,
        })
      end
      search_pos = e + 1
    end
  end
end

return M
