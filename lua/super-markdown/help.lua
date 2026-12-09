local config = require("super-markdown.config")

local M = {}

local help_win = nil
local help_buf = nil
local NS_ID = vim.api.nvim_create_namespace("super_markdown_help")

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
  local k_zen = km.toggle_zen or "<leader>mzz"
  local k_checkbox = km.toggle_checkbox or "<leader>mx"
  local k_diff = km.diff_toggle or "<leader>mdd"

  local sidebar_sec = {
    id = "sidebar",
    title = "󰉋 TOC Sidebar Shortcuts",
    items = {
      { "j / k", "Move & live-preview heading in viewer / editor" },
      { "<CR> / o / Click", "Jump to heading & focus viewer / editor" },
      { "<Tab> / p", "Peek heading without leaving sidebar" },
      { "<Space> / za", "Toggle collapse / expand section (incl. leaf headings)" },
      { "zc / -", "Collapse heading section" },
      { "zo / +", "Expand heading section" },
      { "zM / zR", "Collapse all / Expand all sections" },
      { "zm / zr", "Fold more / Fold less" },
      { "z / Z", "Toggle scroll target: Top (zt) ↔ Center (zz)" },
      { "S / H / L", "Flip sidebar side / Move Left / Move Right" },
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
      { k_web, "Open Live Browser Preview Inside Neovim (Carbonyl)" },
      { k_web_side, "Open Side-by-Side Browser Preview Inside Neovim" },
      { k_web_only, "Open Browser-Only Preview Inside Neovim (Full Window)" },
      { k_web_close, "Kill/Close In-Neovim Browser Preview (or q / <C-q> inside browser)" },
      { k_focus .. " / " .. k_zen, "Toggle Focus Mode / Zen Mode" },
      { k_sticky, "Toggle Sticky Stacked Headers" },
      { k_checkbox, "Toggle Task Checkbox" },
      { k_diff, "Toggle Git Diff Highlights" },
      { ":SuperMarkdown help", "Open this shortcut reference anywhere" },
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
    return { mermaid_sec, viewer_sec, sidebar_sec, editor_sec }
  elseif context == "viewer" or context == "preview" then
    return { viewer_sec, mermaid_sec, sidebar_sec, editor_sec }
  elseif context == "editor" then
    return { editor_sec, viewer_sec, mermaid_sec, sidebar_sec }
  else
    return { sidebar_sec, viewer_sec, mermaid_sec, editor_sec }
  end
end

--- Open the floating shortcut help popup
--- @param context string|nil ("sidebar" | "viewer" | "editor")
function M.open(context)
  if M.is_open() then
    M.close()
  end

  local sections = build_sections(context)
  local lines = {}
  local hl_entries = {}
  local key_col_w = 22

  table.insert(lines, "")
  for s_idx, sec in ipairs(sections) do
    if s_idx > 1 then
      table.insert(lines, "")
    end
    local title_line = "  " .. sec.title
    table.insert(lines, title_line)
    table.insert(hl_entries, { lnum = #lines - 1, col = 0, end_col = #title_line, hl = "SuperMarkdownReviewTitle" })

    local div = "  " .. string.rep("─", 66)
    table.insert(lines, div)
    table.insert(hl_entries, { lnum = #lines - 1, col = 0, end_col = #div, hl = "SuperMarkdownDivider" })

    for _, item in ipairs(sec.items) do
      local key_str = item[1]
      local desc_str = item[2]
      local pad_n = math.max(2, key_col_w - vim.fn.strdisplaywidth(key_str))
      local row_str = "    " .. key_str .. string.rep(" ", pad_n) .. desc_str
      table.insert(lines, row_str)
      table.insert(hl_entries, {
        lnum = #lines - 1,
        col = 4,
        end_col = 4 + #key_str,
        hl = "SuperMarkdownReviewKeyNav",
      })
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
  local width = math.min(74, math.max(50, max_w - 8))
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
    title = " 󰋽 SuperMarkdown Shortcuts ",
    title_pos = "center",
    footer = " [q / <Esc> / ?] Close  |  [j / k] Scroll ",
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
