local M = {}

local function get_hl(name)
  local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
  return (ok and hl) or {}
end

local function to_hex(num)
  return type(num) == "number" and string.format("#%06x", num) or nil
end

local function get_fg(name, fallback)
  local hl = get_hl(name)
  return to_hex(hl.fg) or fallback
end

local function get_bg(name, fallback)
  local hl = get_hl(name)
  return to_hex(hl.bg) or fallback
end

--- Blend two #rrggbb hex colors: alpha in [0, 1] weights fg over bg
local function blend_hex(fg_hex, bg_hex, alpha)
  if not fg_hex or not bg_hex then
    return bg_hex or fg_hex
  end
  local fr, fg, fb = tonumber(fg_hex:sub(2, 3), 16), tonumber(fg_hex:sub(4, 5), 16), tonumber(fg_hex:sub(6, 7), 16)
  local br, bg, bb = tonumber(bg_hex:sub(2, 3), 16), tonumber(bg_hex:sub(4, 5), 16), tonumber(bg_hex:sub(6, 7), 16)
  if not (fr and fg and fb and br and bg and bb) then
    return bg_hex
  end
  local r = math.floor(fr * alpha + br * (1 - alpha) + 0.5)
  local g = math.floor(fg * alpha + bg * (1 - alpha) + 0.5)
  local b = math.floor(fb * alpha + bb * (1 - alpha) + 0.5)
  return string.format("#%02x%02x%02x", math.min(255, math.max(0, r)), math.min(255, math.max(0, g)), math.min(255, math.max(0, b)))
end

function M.setup()
  local set_hl = function(name, opts)
    vim.api.nvim_set_hl(0, name, opts)
  end

  local is_dark = vim.o.background ~= "light"

  -- Dynamically extract colors from the active theme
  local normal_fg = get_fg("Normal", is_dark and "#c0caf5" or "#374151")
  local normal_bg = get_bg("Normal", is_dark and "#1a1b26" or "#ffffff")
  local comment_fg = get_fg("Comment", is_dark and "#6e6f70" or "#9ca3af")
  local delimiter_fg = get_fg("Delimiter", comment_fg)
  local float_border = get_fg("FloatBorder", delimiter_fg)
  local cursorline_bg = get_bg("CursorLine", get_bg("Visual", is_dark and "#24283b" or "#e5e7eb"))

  -- Syntax accents from theme
  local fn_fg = get_fg("Function", get_fg("Title", "#7aa2f7"))
  local id_fg = get_fg("Identifier", "#7dcfff")
  local kw_fg = get_fg("Keyword", get_fg("Statement", "#bb9af7"))
  local type_fg = get_fg("Type", "#08bdba")
  local const_fg = get_fg("Constant", "#5ae0df")
  local spec_fg = get_fg("Special", fn_fg)
  local str_fg = get_fg("String", "#9ece6a")

  -- Headings: distinctly mapped to theme syntax tokens for clear visual hierarchy
  local h1_fg = fn_fg
  local h2_fg = id_fg
  local h3_fg = kw_fg
  local h4_fg = type_fg
  local h5_fg = const_fg
  local h6_fg = spec_fg

  -- Headings: distinct typographic weight (bold, bold-italic, italic) + tinted banners & borders
  set_hl("SuperMarkdownH1", { fg = h1_fg, bold = true })
  set_hl("SuperMarkdownH2", { fg = h2_fg, bold = true })
  set_hl("SuperMarkdownH3", { fg = h3_fg, bold = true })
  set_hl("SuperMarkdownH4", { fg = h4_fg, bold = true, italic = true })
  set_hl("SuperMarkdownH5", { fg = h5_fg, italic = true })
  set_hl("SuperMarkdownH6", { fg = comment_fg, italic = true })

  -- Heading Background Banners (progressive tint intensity so H1 > H2 > H3 > body prose)
  local h1_bg = blend_hex(h1_fg, normal_bg, is_dark and 0.22 or 0.16)
  local h2_bg = blend_hex(h2_fg, normal_bg, is_dark and 0.15 or 0.11)
  local h3_bg = blend_hex(h3_fg, normal_bg, is_dark and 0.09 or 0.07)
  set_hl("SuperMarkdownH1Bg", { fg = h1_fg, bg = h1_bg, bold = true })
  set_hl("SuperMarkdownH2Bg", { fg = h2_fg, bg = h2_bg, bold = true })
  set_hl("SuperMarkdownH3Bg", { fg = h3_fg, bg = h3_bg, bold = true })
  set_hl("SuperMarkdownH4Bg", { fg = h4_fg, bold = true, italic = true })
  set_hl("SuperMarkdownH5Bg", { fg = h5_fg, italic = true })
  set_hl("SuperMarkdownH6Bg", { fg = comment_fg, italic = true })

  -- Heading Structural Borders / Rules (for editorial typographic hierarchy)
  set_hl("SuperMarkdownH1Border", { fg = blend_hex(h1_fg, normal_bg, 0.65) })
  set_hl("SuperMarkdownH2Border", { fg = blend_hex(h2_fg, normal_bg, 0.55) })
  set_hl("SuperMarkdownH3Border", { fg = blend_hex(h3_fg, normal_bg, 0.45) })

  -- Checkboxes
  set_hl("SuperMarkdownCheckboxUnchecked", { fg = comment_fg })
  set_hl("SuperMarkdownCheckboxChecked", { fg = str_fg, bold = true })
  set_hl("SuperMarkdownCheckboxCanceled", { fg = comment_fg, strikethrough = true })
  set_hl("SuperMarkdownCheckboxProgress", { fg = const_fg })
  set_hl("SuperMarkdownCheckboxImportant", { fg = spec_fg, bold = true })
  set_hl("SuperMarkdownCheckboxQuestion", { fg = kw_fg })

  -- Callouts
  set_hl("SuperMarkdownCalloutNote", { fg = fn_fg, bold = true })
  set_hl("SuperMarkdownCalloutTip", { fg = str_fg, bold = true })
  set_hl("SuperMarkdownCalloutImportant", { fg = kw_fg, bold = true })
  set_hl("SuperMarkdownCalloutWarning", { fg = const_fg, bold = true })
  set_hl("SuperMarkdownCalloutCaution", { fg = spec_fg, bold = true })
  set_hl("SuperMarkdownCalloutDanger", { fg = spec_fg, bold = true })
  set_hl("SuperMarkdownCalloutTodo", { fg = type_fg, bold = true })
  set_hl("SuperMarkdownCalloutInfo", { fg = id_fg, bold = true })
  set_hl("SuperMarkdownCalloutQuestion", { fg = kw_fg, bold = true })
  set_hl("SuperMarkdownCalloutAbstract", { fg = id_fg, bold = true })
  set_hl("SuperMarkdownCalloutApproved", { fg = str_fg, bold = true })
  set_hl("SuperMarkdownCalloutRejected", { fg = spec_fg, bold = true })
  set_hl("SuperMarkdownCalloutAgent", { fg = kw_fg, bold = true })
  set_hl("SuperMarkdownCalloutDecision", { fg = id_fg, bold = true })
  set_hl("SuperMarkdownCalloutAssumption", { fg = const_fg, bold = true })
  set_hl("SuperMarkdownCalloutSecurity", { fg = spec_fg, bold = true })
  set_hl("SuperMarkdownCalloutBreaking", { fg = spec_fg, bold = true })
  set_hl("SuperMarkdownCalloutPerformance", { fg = type_fg, bold = true })
  set_hl("SuperMarkdownCalloutRisk", { fg = const_fg, bold = true })
  set_hl("SuperMarkdownCalloutRationale", { fg = fn_fg, bold = true })
  set_hl("SuperMarkdownCalloutPrompt", { fg = kw_fg, bold = true })
  set_hl("SuperMarkdownCalloutReview", { fg = const_fg, bold = true })

  -- Tables
  set_hl("SuperMarkdownTableBorder", { fg = float_border })
  set_hl("SuperMarkdownTableHeader", { fg = h1_fg, bold = true })

  -- Codeblocks
  set_hl("SuperMarkdownCodeBorder", { fg = float_border })
  set_hl("SuperMarkdownCodeBlock", { bg = normal_bg })
  set_hl("SuperMarkdownCodeLang", { fg = fn_fg, bold = true })

  -- Dividers
  set_hl("SuperMarkdownDivider", { fg = float_border })

  -- Links & Inline Text Styles
  set_hl("SuperMarkdownLink", { fg = id_fg, underline = true })
  set_hl("SuperMarkdownBold", { fg = normal_fg, bold = true })
  set_hl("SuperMarkdownItalic", { fg = kw_fg, italic = true })
  set_hl("SuperMarkdownInlineCode", { fg = const_fg, bg = cursorline_bg })

  -- List Items & Key-Value Contrast
  set_hl("SuperMarkdownListBullet", { fg = fn_fg })
  set_hl("SuperMarkdownListBulletSub", { fg = id_fg })
  set_hl("SuperMarkdownListNumber", { fg = fn_fg, bold = true })
  set_hl("SuperMarkdownListKey", { fg = id_fg, bold = true })
  set_hl("SuperMarkdownListColon", { fg = comment_fg })
  set_hl("SuperMarkdownIndentGuide", { fg = comment_fg })

  -- Blockquotes
  set_hl("SuperMarkdownQuote", { fg = comment_fg, italic = true })
  set_hl("SuperMarkdownQuoteBorder", { fg = float_border })

  -- Mermaid Indicators & Syntax Highlighting (Muted & Theme-Related)
  local box_fg = float_border
  local arrow_fg = spec_fg
  set_hl("SuperMarkdownMermaidBox", { fg = box_fg })
  set_hl("SuperMarkdownMermaidType", { fg = box_fg }) -- box borders in ascii diagrams
  set_hl("SuperMarkdownMermaidArrow", { fg = arrow_fg }) -- arrows ▶, ▼, -->
  set_hl("SuperMarkdownMermaidNodeLabel", { fg = normal_fg }) -- readable node text inside boxes
  set_hl("SuperMarkdownMermaidEdgeLabel", { fg = type_fg, italic = true }) -- edge labels [text]
  set_hl("SuperMarkdownMermaidNodeId", { fg = id_fg }) -- node identifiers
  set_hl("SuperMarkdownMermaidReady", { fg = comment_fg }) -- subtle [Live In-Buffer Render] badge
  set_hl("SuperMarkdownMermaidWait", { fg = const_fg, italic = true })
  set_hl("SuperMarkdownMermaidError", { fg = spec_fg })
  set_hl("SuperMarkdownMermaidKeyword", { fg = kw_fg, bold = true })
  set_hl("SuperMarkdownMermaidComment", { fg = comment_fg, italic = true })
  set_hl("SuperMarkdownMermaidString", { fg = str_fg })
  set_hl("SuperMarkdownMermaidNumber", { fg = const_fg })

  -- TOC Sidebar (High-contrast inverted active highlight)
  set_hl("SuperMarkdownTocTitle", { fg = fn_fg, bold = true })
  set_hl("SuperMarkdownTocActive", { fg = normal_bg, bg = fn_fg, bold = true })
  set_hl("SuperMarkdownTocActiveIndicator", { fg = normal_bg, bg = fn_fg, bold = true })
  for i = 1, 6 do
    set_hl("SuperMarkdownTocH" .. i, { link = "SuperMarkdownH" .. i })
  end

  -- Spec & LLM Traceability Badges
  set_hl("SuperMarkdownSpecBadgeImpl", { fg = id_fg, bg = cursorline_bg, bold = true })
  set_hl("SuperMarkdownSpecBadgeTest", { fg = str_fg, bg = cursorline_bg, bold = true })
  set_hl("SuperMarkdownSpecReqId", { fg = const_fg, bold = true })

  -- Header Folder Icons
  set_hl("SuperMarkdownFolderOpen", { fg = const_fg, bold = true })
  set_hl("SuperMarkdownFolderClosed", { fg = fn_fg, bold = true })

  -- Focus Mode (Dimmed text outside active block)
  local has_diag = vim.fn.hlexists("DiagnosticUnnecessary") == 1
  set_hl("SuperMarkdownDimmed", {
    fg = comment_fg,
    link = has_diag and "DiagnosticUnnecessary" or nil,
    default = true,
  })

  -- Executive Skim Mode (Prose Dimmer)
  set_hl("SuperMarkdownSkimDimmed", { fg = comment_fg, italic = true })
  set_hl("SuperMarkdownSkimLine", {})

  -- AI Boilerplate & Fluff Radar
  set_hl("SuperMarkdownAiFluff", { fg = comment_fg, strikethrough = true, italic = true })
  set_hl("SuperMarkdownAiFluffBadge", { fg = const_fg, italic = true })

  -- Critical Risk & Destructive Impact Radar
  set_hl("SuperMarkdownRiskHigh", { fg = spec_fg, bold = true })
  set_hl("SuperMarkdownRiskSec", { fg = kw_fg, bold = true })

  -- Acceptance Criteria (AC) & BDD (Given / When / Then)
  set_hl("SuperMarkdownBddGiven", { fg = id_fg, bold = true })
  set_hl("SuperMarkdownBddWhen", { fg = const_fg, bold = true })
  set_hl("SuperMarkdownBddThen", { fg = str_fg, bold = true })
  set_hl("SuperMarkdownBddAnd", { fg = comment_fg })

  -- Human Review & Approval Status Badges
  set_hl("SuperMarkdownReviewApproved", { fg = str_fg, bold = true })
  set_hl("SuperMarkdownReviewRejected", { fg = spec_fg, bold = true })
  set_hl("SuperMarkdownReviewQuestion", { fg = kw_fg, bold = true })

  -- Review Cockpit & Floating UI Elements
  set_hl("SuperMarkdownReviewTitle", { fg = fn_fg, bold = true })
  set_hl("SuperMarkdownReviewLabel", { fg = id_fg, bold = true })
  set_hl("SuperMarkdownReviewSectionTitle", { fg = normal_fg, bold = true })
  set_hl("SuperMarkdownReviewClean", { fg = str_fg })
  set_hl("SuperMarkdownReviewHazard", { fg = spec_fg, bold = true })
  set_hl("SuperMarkdownReviewKeyApprove", { fg = str_fg, bold = true })
  set_hl("SuperMarkdownReviewKeyReject", { fg = spec_fg, bold = true })
  set_hl("SuperMarkdownReviewKeyQuestion", { fg = kw_fg, bold = true })
  set_hl("SuperMarkdownReviewKeyComment", { fg = id_fg, bold = true })
  set_hl("SuperMarkdownReviewKeyNav", { fg = const_fg, bold = true })
  set_hl("SuperMarkdownReviewKeyExport", { fg = type_fg, bold = true })
  set_hl("SuperMarkdownReviewDiffAdd", { fg = str_fg, bold = true })
  set_hl("SuperMarkdownReviewDiffMod", { fg = const_fg, bold = true })
  set_hl("SuperMarkdownReviewDiffDel", { fg = spec_fg, bold = true })

  -- Rich Git Diff Color Coding (unmistakable green adds, red deletes, amber inline modifications, blue moves)
  local diff_add_fg = get_fg("DiagnosticOk", get_fg("Added", is_dark and "#3fb950" or "#1a7f37"))
  local diff_mod_fg = get_fg("DiagnosticWarn", get_fg("Changed", is_dark and "#d29922" or "#9a6700"))
  local diff_del_fg = get_fg("DiagnosticError", get_fg("Removed", is_dark and "#f85149" or "#cf222e"))
  local diff_move_fg = get_fg("DiagnosticInfo", get_fg("Function", is_dark and "#58a6ff" or "#0969da"))

  local line_alpha = is_dark and 0.25 or 0.18
  local word_alpha = is_dark and 0.46 or 0.34

  local add_bg = blend_hex(diff_add_fg, normal_bg, line_alpha)
  local add_word_bg = blend_hex(diff_add_fg, normal_bg, word_alpha)
  local mod_bg = blend_hex(diff_mod_fg, normal_bg, is_dark and 0.20 or 0.14)
  local mod_word_bg = blend_hex(diff_mod_fg, normal_bg, is_dark and 0.40 or 0.30)
  local del_bg = blend_hex(diff_del_fg, normal_bg, line_alpha)
  local del_word_bg = blend_hex(diff_del_fg, normal_bg, word_alpha)
  local split_change_bg = blend_hex(diff_mod_fg, normal_bg, is_dark and 0.11 or 0.09)
  local move_bg = blend_hex(diff_move_fg, normal_bg, is_dark and 0.16 or 0.12)

  set_hl("SuperMarkdownDiffAddLine", { bg = add_bg })
  set_hl("SuperMarkdownDiffAddWord", { bg = add_word_bg, bold = true })
  set_hl("SuperMarkdownDiffChangeLine", { bg = mod_bg })
  set_hl("SuperMarkdownDiffChangeWord", { bg = mod_word_bg, bold = true })
  set_hl("SuperMarkdownDiffDeleteLine", { fg = blend_hex(diff_del_fg, normal_fg, 0.40), bg = del_bg, italic = true })
  set_hl("SuperMarkdownDiffDeleteWord", { fg = diff_del_fg, bg = del_word_bg, strikethrough = true })

  -- Side-by-side diff split groups:
  -- Pure adds (green), pure deletes (red), in-place modified lines (calm subtle amber line + surgical red/green word pills), moved lines (cool blue)
  set_hl("SuperMarkdownDiffSplitAddLine", { bg = add_bg })
  set_hl("SuperMarkdownDiffSplitAddWord", { bg = add_word_bg, bold = true })
  set_hl("SuperMarkdownDiffSplitDelLine", { bg = del_bg })
  set_hl("SuperMarkdownDiffSplitDelWord", { bg = del_word_bg, bold = true })
  set_hl("SuperMarkdownDiffSplitChangeLine", { bg = split_change_bg })
  set_hl("SuperMarkdownDiffSplitChangeOldWord", { bg = del_word_bg, bold = true })
  set_hl("SuperMarkdownDiffSplitChangeNewWord", { bg = add_word_bg, bold = true })
  set_hl("SuperMarkdownDiffSplitMoveLine", { bg = move_bg })
  set_hl("SuperMarkdownDiffSplitFiller", { fg = comment_fg, bg = blend_hex(comment_fg, normal_bg, is_dark and 0.08 or 0.06) })

  set_hl("SuperMarkdownDiffSignAdd", { fg = diff_add_fg, bold = true })
  set_hl("SuperMarkdownDiffSignChange", { fg = diff_mod_fg, bold = true })
  set_hl("SuperMarkdownDiffSignDelete", { fg = diff_del_fg, bold = true })
  set_hl("SuperMarkdownDiffSignMove", { fg = diff_move_fg, bold = true })

  set_hl("SuperMarkdownDiffBadgeAdd", { fg = diff_add_fg, bg = add_bg, bold = true })
  set_hl("SuperMarkdownDiffBadgeChange", { fg = diff_mod_fg, bg = mod_bg, bold = true })
  set_hl("SuperMarkdownDiffBadgeDelete", { fg = diff_del_fg, bg = del_bg, bold = true })
  set_hl("SuperMarkdownDiffBadgeMove", { fg = diff_move_fg, bg = move_bg, bold = true })
end

-- Auto-update highlights on colorscheme switch
local augroup = vim.api.nvim_create_augroup("SuperMarkdownHighlightsAuto", { clear = true })
vim.api.nvim_create_autocmd("ColorScheme", {
  group = augroup,
  callback = function()
    M.setup()
  end,
})

return M
