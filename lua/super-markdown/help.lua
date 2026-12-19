local config = require("super-markdown.config")

local M = {}

local help_win = nil
local help_buf = nil
local NS_ID = vim.api.nvim_create_namespace("super_markdown_help")
local AUG = vim.api.nvim_create_augroup("SuperMarkdownHelpColors", { clear = true })

local function hl_fg(name, fallback)
  local ok, h = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
  return (ok and h and h.fg) or fallback
end

function M.setup_highlights()
  local normal_fg = hl_fg("NormalFloat", hl_fg("Normal", nil))
  local defs = {
    SuperMarkdownHelpTitle = { fg = hl_fg("Title", 0x8cb6ff), bold = true },
    SuperMarkdownHelpRule = { fg = hl_fg("FloatBorder", hl_fg("Comment", 0x6e6f70)) },
    SuperMarkdownHelpSecSidebar = { fg = hl_fg("DiagnosticInfo", 0x78a9ff), bold = true },
    SuperMarkdownHelpSecViewer = { fg = hl_fg("DiagnosticOk", 0x25be6a), bold = true },
    SuperMarkdownHelpSecEditor = { fg = hl_fg("DiagnosticWarn", 0xe0af68), bold = true },
    SuperMarkdownHelpSecMermaid = { fg = hl_fg("DiagnosticError", 0xee5396), bold = true },
    SuperMarkdownHelpSecDiff = { fg = hl_fg("DiffAdd", hl_fg("String", 0x42be65)), bold = true },
    SuperMarkdownHelpSecSpec = { fg = hl_fg("Special", 0xbe95ff), bold = true },
    SuperMarkdownHelpKey = { fg = hl_fg("Identifier", 0x33b1ff), bold = true },
    SuperMarkdownHelpSpecialKey = { fg = hl_fg("Constant", 0x5ae0df), bold = true },
    SuperMarkdownHelpCmd = { fg = hl_fg("Keyword", 0xbe95ff), bold = true },
    SuperMarkdownHelpSep = { fg = hl_fg("Comment", 0x6e6f70) },
    SuperMarkdownHelpDesc = { fg = normal_fg },
    SuperMarkdownHelpNote = { fg = hl_fg("Comment", 0x8890a0), italic = true },
  }
  for group, spec in pairs(defs) do
    pcall(vim.api.nvim_set_hl, 0, group, spec)
  end
end

vim.api.nvim_create_autocmd("ColorScheme", {
  group = AUG,
  callback = M.setup_highlights,
})

local SEC_HL = {
  sidebar = "SuperMarkdownHelpSecSidebar",
  viewer = "SuperMarkdownHelpSecViewer",
  editor = "SuperMarkdownHelpSecEditor",
  mermaid = "SuperMarkdownHelpSecMermaid",
  diff = "SuperMarkdownHelpSecDiff",
  spec = "SuperMarkdownHelpSecSpec",
}

function M.is_open()
  return help_win ~= nil and vim.api.nvim_win_is_valid(help_win)
end

function M.close()
  local w = help_win
  local b = help_buf
  help_win = nil
  help_buf = nil
  if w and vim.api.nvim_win_is_valid(w) then
    pcall(vim.api.nvim_win_close, w, true)
  end
  if b and vim.api.nvim_buf_is_valid(b) then
    pcall(vim.api.nvim_buf_delete, b, { force = true })
  end
end

local function build_sections(context)
  local km = (config.options and config.options.keymaps) or {}
  local k_preview = km.preview_pane or "<leader>mv"
  local k_reader = km.reader_mode or "<leader>mV"
  local k_sidebar = km.toc_sidebar or "<leader>ms"
  local k_toc = km.toc or "<leader>mo"
  local k_render = km.toggle_render or "<leader>mT"
  local k_auto_render = km.toggle_auto_render or "<leader>mA"
  local k_scroll_sync = km.toggle_scroll_sync or "<leader>mY"
  local k_mmd_toggle = km.toggle_mermaid_renderer or "<leader>mm"
  local k_mmd_preview = km.mermaid_preview or "<leader>mp"
  local k_web = km.web_preview or "<leader>mW"
  local k_web_side = km.web_preview_side or "<leader>mB"
  local k_web_only = km.web_preview_only or "<leader>mO"
  local k_web_close = km.web_preview_close or "<leader>mQ"
  local k_editor = km.toggle_editor or "<leader>me"
  local k_auto = km.auto_refresh or "<leader>ma"
  local k_sticky = km.toggle_sticky or "<leader>mH"
  local k_focus = km.toggle_focus or "<leader>mf"
  local k_skim = km.toggle_skim or "<leader>mX"
  local k_zen = km.toggle_zen or "<leader>mzz"
  local k_checkbox = km.toggle_checkbox or "<leader>mx"
  local k_table_fmt = km.format_table or "<leader>mtf"
  local k_link = km.follow_link or "<leader>ml"
  local k_peek = km.preview_ref or "<leader>mK"
  local k_diff = km.diff_toggle or "<leader>mdd"
  local k_diff_hud = km.diff_dashboard or "<leader>mdc"
  local k_diff_split = km.diff_split or "<leader>mds"
  local k_diff_inline = km.diff_inline or "<leader>mdi"
  local k_diff_cp = km.diff_checkpoint or "<leader>mdk"
  local k_diff_base = km.diff_base_toggle or "<leader>mdb"
  local k_diff_pick = km.diff_base_picker or "<leader>mdB"
  local k_diff_only = km.diff_changed_only or "<leader>mD"
  local k_diff_focus = km.diff_focus_changes or "<leader>mdF"
  local k_hunk_acc = km.hunk_accept or "<leader>mda"
  local k_hunk_uns = km.hunk_unstage or "<leader>mdu"
  local k_hunk_rev = km.hunk_revert or "<leader>mdx"
  local k_sec_acc = km.section_accept or "<leader>mdA"
  local k_sec_rev = km.section_revert or "<leader>mdX"
  local k_stale = km.stale_approval_diff or "<leader>mdS"
  local k_ask_ai = km.harness_ask or "<leader>mgi"
  local k_send_dir = km.harness_send_directives or "<leader>mgd"
  local k_eyeball = km.eyeball or "<leader>mE"
  local k_cockpit = km.review_session or "<leader>mrs"
  local k_rev_app = km.review_approve or "<leader>mra"
  local k_rev_rej = km.review_reject or "<leader>mrr"
  local k_rev_q = km.review_question or "<leader>mrq"
  local k_rev_c = km.review_comment or "<leader>mrc"
  local k_rev_exp = km.review_export or "<leader>mre"
  local k_spec_dash = km.spec_dashboard or "<leader>mSs"
  local k_spec_lint = km.spec_lint or "<leader>mSl"
  local k_spec_inv = km.spec_invariants or "<leader>mSi"
  local k_spec_tr = km.traceability or "<leader>mSt"
  local k_cmd_t = km.cmd_toggle or "<leader>mct"

  local sidebar_sec = {
    id = "sidebar",
    title = "󰉋 TOC Sidebar Shortcuts",
    items = {
      { "j / k", "Move & live-preview heading in viewer / editor" },
      { "/ / f / Click top", "Quick-filter headings live at top of TOC (c or <Esc> to clear)" },
      { "<CR> / o / Click", "Jump to heading & focus viewer / editor" },
      { "<Tab> / p", "Peek heading without leaving sidebar" },
      { "<Space> / za", "Toggle collapse / expand section (incl. leaf headings)" },
      { "zc / -", "Collapse heading section" },
      { "zo / +", "Expand heading section" },
      { "zM / zR", "Collapse all / Expand all sections" },
      { "zm / zr", "Fold more / Fold less" },
      { "z / Z", "Toggle scroll target: Top (zt) ↔ Center (zz)" },
      { "S / H / L", "Flip sidebar side / Move Left / Move Right" },
      { "> / < / =", "Widen / Narrow / Reset TOC sidebar width" },
      { "e", "Toggle Editor split visibility" },
      { "a / " .. k_auto, "Toggle Interval Auto-Refresh" },
      { "r", "Force refresh & reload from disk" },
      { "X / " .. k_sticky, "Toggle Sticky Stacked Headers" },
      { "q / <Esc> / t", "Close TOC Sidebar" },
      { "?", "Toggle this help popup" },
    },
  }

  local viewer_sec = {
    id = "viewer",
    title = "󰍔 Live Preview Pane (Viewer) Shortcuts",
    items = {
      { "<Space> / za", "Toggle heading fold across views (incl. leaf headings)" },
      { "<CR>", "Toggle fold on heading, or jump to source line" },
      { "zc / -", "Collapse heading section across views" },
      { "zo / +", "Expand heading section across views" },
      { "zM / zR", "Collapse all / Expand all sections" },
      { "zm / zr", "Fold more / Fold less" },
      { "t / " .. k_sidebar, "Toggle TOC Sidebar" },
      { "T / " .. k_toc, "Open TOC Fuzzy Picker" },
      { "S", "Flip TOC Sidebar position (Left ↔ Right)" },
      { "e / " .. k_editor, "Toggle Editor split visibility" },
      { "E / " .. k_reader, "Reader Mode (Viewer + TOC Sidebar, hide editor)" },
      { "s", "Cycle Scroll Sync (Both / Src→Prv / Prv→Src / Off)" },
      { "a / " .. k_auto, "Toggle Interval Auto-Refresh" },
      { "r", "Force refresh & check disk changes" },
      { k_mmd_toggle, "Cycle Mermaid Renderer (Termaid / Internal / MMDC PNG)" },
      { "= / _ / z0", "Zoom In / Zoom Out / Reset Mermaid Diagrams" },
      { "p / " .. k_mmd_preview, "Open Mermaid Diagram in Floating Zoom/Pan Preview" },
      { "b", "Open Mermaid PNG (.mmdc/) in Dedicated Buffer" },
      { "gx", "Follow link under cursor" },
      { "Double-Click", "Jump to editable source buffer at clicked line" },
      { "q / <Esc>", "Close Live Preview Pane" },
      { "?", "Toggle this help popup" },
    },
  }

  local editor_sec = {
    id = "editor",
    title = "󰈚 Markdown Editor Shortcuts",
    items = {
      { k_preview, "Toggle Live Preview Pane (Viewer)" },
      { k_reader, "Enter Reader Mode (Viewer + TOC Sidebar)" },
      { k_sidebar .. " / " .. k_toc, "Toggle TOC Sidebar / Open TOC Picker" },
      { k_render, "Toggle In-Buffer Visual Rendering" },
      { k_auto_render, "Toggle Edit Auto-Render (Live vs Save/Manual)" },
      { k_scroll_sync, "Toggle/Cycle Scroll Sync (Both/Src/Prv/Off)" },
      { k_mmd_toggle, "Cycle Mermaid Renderer (Termaid / Internal / MMDC PNG)" },
      { k_mmd_preview, "Open Floating Mermaid Preview" },
      { k_web, "Open Live Browser Preview (External Browser / Carbonyl)" },
      { k_web_side, "Open Side-by-Side Live Browser Preview" },
      { k_web_only, "Open Browser-Only Preview Inside Neovim (Full Window)" },
      { k_web_close, "Kill/Close Browser Preview & Stop Server" },
      { k_focus .. " / " .. k_skim .. " / " .. k_zen, "Toggle Focus Mode / Executive Skim / Zen Zoom" },
      { k_sticky, "Toggle Sticky Stacked Headers (stack / last)" },
      { k_checkbox .. " / " .. k_table_fmt, "Toggle Task Checkbox / Format Markdown Table" },
      { k_link .. " / " .. k_peek .. " / K", "Follow Link / Peek Ref / Live Spec LSP Hover" },
      { k_cmd_t, "Toggle Single-Line ↔ Multiline Bash/PowerShell Command" },
      { (km.help or "<leader>m?") .. " / :SuperMarkdown help", "Open this colorful shortcut cheatsheet anywhere" },
    },
  }

  local diff_sec = {
    id = "diff",
    title = "󰜥 Diff Triage & AI Harness Review Loop",
    items = {
      { k_diff .. " / " .. k_diff_hud, "Toggle Git Diff Highlights / Open Diff Review HUD" },
      { k_diff_split, "Intelligent 4-State Side-by-Side Diff (w ws, f fold)" },
      { k_diff_inline, "Toggle Inline Previous/Deleted Ghost Lines" },
      { k_diff_base .. " / " .. k_diff_pick, "Cycle Base (Index➔HEAD➔CP) / Pick Branch or Commit" },
      { k_diff_only .. " / " .. k_diff_focus, "Changed-Only View / Focus ONLY Changes vs Branch" },
      { k_hunk_acc .. " / " .. k_hunk_uns .. " / " .. k_hunk_rev, "Accept(Stage) / Unstage / Revert Hunk at Cursor" },
      { k_sec_acc .. " / " .. k_sec_rev, "Accept(Stage) / Revert All Hunks in Section" },
      { k_diff_cp .. " / " .. k_stale, "Set Review Checkpoint / Inspect Stale Approval Diff" },
      { k_ask_ai .. " / " .. k_send_dir, "Dispatch Targeted Edit / Pending Directives to AI" },
      { "]c / [c", "Jump to Next / Previous Changed Hunk" },
    },
  }

  local spec_sec = {
    id = "spec",
    title = "󰍔 Spec Review, Eyeballer & Traceability",
    items = {
      { k_eyeball .. " / " .. k_cockpit, "Open Spec Eyeballer HUD / Interactive Review Cockpit" },
      { k_rev_app .. " / " .. k_rev_rej, "Approve Section / Request AI Revision" },
      { k_rev_q .. " / " .. k_rev_c, "Add Agent Question / Human Review Comment" },
      { k_rev_exp, "Export Compiled Review Feedback Prompt" },
      { k_spec_dash .. " / " .. k_spec_lint, "Spec Health Dashboard / Ambiguity & Clarity Linter" },
      { k_spec_inv .. " / " .. k_spec_tr, "Domain Invariants Validator / Traceability Matrix" },
      { "]r / ]q / ]b / ]t", "Next Requirement / Question / Blocker / Pending Task" },
      { "]w / ]a / ]s / ]k", "Next Risk / AI Fluff / BDD Scenario / Review Note" },
    },
  }

  local mermaid_sec = {
    id = "mermaid",
    title = "󰡷 Mermaid Preview Shortcuts",
    items = {
      { "+ / = / -", "Zoom In / Zoom Out (PNG & ASCII)" },
      { "h / j / k / l / Arrows", "Pan Across Large Diagrams / Zoomed PNGs" },
      { "0", "Reset Zoom & Pan to 100%" },
      { "S", "Save Current / Zoomed High-Res PNG to .mmdc/" },
      { "b", "Open .mmdc/*.png Image in Dedicated Buffer" },
      { "t / " .. k_mmd_toggle, "Cycle Mermaid Renderer (Termaid / Internal / MMDC PNG)" },
      { "T", "Toggle mmdc PNG Theme (Dark ↔ Light)" },
      { "a", "Toggle Image (PNG) ↔ ASCII View" },
      { "r", "Force Re-render & Clear Diagram Cache" },
      { "s", "Open Full Live Preview Pane Split" },
      { "w", "Open Live Browser Preview (Mermaid.js)" },
      { "v", "Open in VS Code Preview" },
      { "o", "Open Rendered PNG/SVG in External Viewer" },
      { "q / <Esc>", "Close Mermaid Preview" },
      { "?", "Toggle this help popup" },
    },
  }

  if context == "mermaid" then
    return { mermaid_sec, viewer_sec, sidebar_sec, editor_sec, diff_sec, spec_sec }
  elseif context == "viewer" or context == "preview" then
    return { viewer_sec, diff_sec, mermaid_sec, sidebar_sec, editor_sec, spec_sec }
  elseif context == "diff" then
    return { diff_sec, spec_sec, editor_sec, viewer_sec, sidebar_sec, mermaid_sec }
  elseif context == "editor" then
    return { editor_sec, diff_sec, spec_sec, viewer_sec, mermaid_sec, sidebar_sec }
  else
    return { sidebar_sec, viewer_sec, diff_sec, spec_sec, mermaid_sec, editor_sec }
  end
end

--- Open the floating shortcut help popup
--- @param context string|nil ("sidebar" | "viewer" | "editor")
function M.open(context)
  if M.is_open() then
    M.close()
  end
  M.setup_highlights()

  local sections = build_sections(context)
  local lines = {}
  local hl_entries = {}
  local key_col_w = 24
  local bullet = "•"

  table.insert(lines, "")
  for s_idx, sec in ipairs(sections) do
    if s_idx > 1 then
      table.insert(lines, "")
    end
    local sec_hl = SEC_HL[sec.id] or "SuperMarkdownHelpTitle"
    local title_line = "  ▸ " .. sec.title
    table.insert(lines, title_line)
    table.insert(hl_entries, { lnum = #lines - 1, col = 2, end_col = #title_line, hl = sec_hl })

    local div = "  " .. string.rep("─", 70)
    table.insert(lines, div)
    table.insert(hl_entries, { lnum = #lines - 1, col = 2, end_col = #div, hl = "SuperMarkdownHelpRule" })

    for _, item in ipairs(sec.items) do
      local key_str = item[1]
      local desc_str = item[2]
      local pad_n = math.max(2, key_col_w - vim.fn.strdisplaywidth(key_str))
      local prefix = "    " .. bullet .. " "
      local row_str = prefix .. key_str .. string.rep(" ", pad_n) .. desc_str
      local lnum = #lines
      table.insert(lines, row_str)

      table.insert(hl_entries, { lnum = lnum, col = 4, end_col = 4 + #bullet, hl = sec_hl })
      local ks = #prefix
      local ke = ks + #key_str
      if key_str:sub(1, 1) == ":" then
        table.insert(hl_entries, { lnum = lnum, col = ks, end_col = ke, hl = "SuperMarkdownHelpCmd" })
      else
        table.insert(hl_entries, { lnum = lnum, col = ks, end_col = ke, hl = "SuperMarkdownHelpKey" })
        local p = 1
        while true do
          local s, e = key_str:find("<[^>]+>", p)
          if not s then break end
          table.insert(hl_entries, { lnum = lnum, col = ks + s - 1, end_col = ks + e, hl = "SuperMarkdownHelpSpecialKey" })
          p = e + 1
        end
        p = 1
        while true do
          local s, e = key_str:find(" / ", p, true)
          if not s then break end
          table.insert(hl_entries, { lnum = lnum, col = ks + s - 1, end_col = ks + e, hl = "SuperMarkdownHelpSep" })
          p = e + 1
        end
        local cs, ce = key_str:find(":SuperMarkdown[%w_%- ]*", 1)
        if cs then
          table.insert(hl_entries, { lnum = lnum, col = ks + cs - 1, end_col = ks + ce, hl = "SuperMarkdownHelpCmd" })
        end
      end

      local ds = ke + pad_n
      table.insert(hl_entries, { lnum = lnum, col = ds, end_col = #row_str, hl = "SuperMarkdownHelpDesc" })
      local np = 1
      while true do
        local s, e = desc_str:find("%b()", np)
        if not s then break end
        table.insert(hl_entries, { lnum = lnum, col = ds + s - 1, end_col = ds + e, hl = "SuperMarkdownHelpNote" })
        np = e + 1
      end
    end
  end
  table.insert(lines, "")

  help_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[help_buf].buftype = "nofile"
  vim.bo[help_buf].bufhidden = "wipe"
  vim.bo[help_buf].swapfile = false
  vim.bo[help_buf].filetype = "supermarkdown_help"

  vim.api.nvim_buf_set_lines(help_buf, 0, -1, false, lines)
  vim.bo[help_buf].modifiable = false

  for _, e in ipairs(hl_entries) do
    pcall(vim.api.nvim_buf_set_extmark, help_buf, NS_ID, e.lnum, e.col, {
      end_col = e.end_col,
      hl_group = e.hl,
      priority = 100,
    })
  end

  local ui = vim.api.nvim_list_uis()[1]
  local max_w = (ui and ui.width) or vim.o.columns or 100
  local max_h = (ui and ui.height) or vim.o.lines or 40
  local width = math.min(82, math.max(58, max_w - 8))
  local height = math.min(#lines, math.max(12, max_h - 6))
  local row = math.max(1, math.floor((max_h - height) / 2) - 1)
  local col = math.max(1, math.floor((max_w - width) / 2))

  help_win = vim.api.nvim_open_win(help_buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = row,
    col = col,
    style = "minimal",
    border = "rounded",
    title = " 󰋽 SuperMarkdown Shortcuts & Cheatsheet ",
    title_pos = "center",
    footer = " [q / <Esc> / ?] Close  │  [j / k] Scroll ",
    footer_pos = "center",
  })

  pcall(vim.api.nvim_set_option_value, "cursorline", true, { win = help_win })
  pcall(vim.api.nvim_set_option_value, "wrap", false, { win = help_win })

  local function hmap(lhs, rhs)
    vim.keymap.set("n", lhs, rhs, { buffer = help_buf, nowait = true, silent = true, noremap = true })
  end
  hmap("q", M.close)
  hmap("Q", M.close)
  hmap("<Esc>", M.close)
  hmap("?", M.close)
  hmap("<CR>", M.close)

  local aug = vim.api.nvim_create_augroup("SuperMarkdownHelpPopup", { clear = true })
  vim.api.nvim_create_autocmd("BufLeave", {
    group = aug,
    buffer = help_buf,
    once = true,
    callback = function()
      M.close()
    end,
  })
end

function M.toggle(context)
  if M.is_open() then
    M.close()
  else
    M.open(context)
  end
end

return M
