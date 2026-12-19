local M = {}

M.defaults = {
  enabled = true,
  filetypes = { "markdown", "md", "markdown.mdx" },
  debounce_ms = 70,

  -- In-buffer rendering options
  render = {
    enabled = true,
    auto_render = true, -- automatically re-render on TextChanged/TextChangedI in edit mode (false = render on save/manual)
    disable_conflicting_renderers = true, -- suppress render-markdown.nvim / markview.nvim on managed buffers to prevent overlay collisions
    conceallevel = 2,
    concealcursor = "nc", -- "nc" keeps rendered UI clean while navigating in normal mode, and reveals raw markdown in insert/visual mode
    headings = {
      enabled = true,
      style = "editorial", -- "editorial" (distinct H1 framed banner, H2 double-rule, H3 accented rule, H4 bold-italic, H5/H6 subtle) or "minimal"
      spacing = { above = 1, below = 0 }, -- vertical breathing room above major headings (H1/H2)
      spec_badges = true, -- render live task rollup, blocker, question, and @impl/@test badges on headings
      folder_icon = false, -- fold column already shows +/- in gutter; folded sections show 󰉋 in foldtext
      open_folder_icon = "󰝰 ",
      closed_folder_icon = "󰉋 ",
      icons = { "󰲡 ", "󰲣 ", "󰲥 ", "󰲧 ", "󰲩 ", "󰲫 " },
      signs = { "◉", "○", "✸", "◇", "▪", "▫" },
      backgrounds = {
        "SuperMarkdownH1Bg",
        "SuperMarkdownH2Bg",
        "SuperMarkdownH3Bg",
        "SuperMarkdownH4Bg",
        "SuperMarkdownH5Bg",
        "SuperMarkdownH6Bg",
      },
      foregrounds = {
        "SuperMarkdownH1",
        "SuperMarkdownH2",
        "SuperMarkdownH3",
        "SuperMarkdownH4",
        "SuperMarkdownH5",
        "SuperMarkdownH6",
      },
    },
    checkboxes = {
      enabled = true,
      icons = {
        unchecked = { icon = "󰄱 ", hl = "SuperMarkdownCheckboxUnchecked" },
        checked = { icon = "󰄵 ", hl = "SuperMarkdownCheckboxChecked" },
        canceled = { icon = "󰡖 ", hl = "SuperMarkdownCheckboxCanceled" },
        progress = { icon = "󰄰 ", hl = "SuperMarkdownCheckboxProgress" },
        important = { icon = "󰀦 ", hl = "SuperMarkdownCheckboxImportant" },
        question = { icon = "󰋽 ", hl = "SuperMarkdownCheckboxQuestion" },
      },
    },
    lists = {
      enabled = true,
      bullets = { "● ", "○ ", "▪ ", "▫ " },
      indent_guides = true,
      key_contrast = true, -- emphasize **Key**: and **Key** - in lists for scannability
    },
    inline_code = {
      enabled = true,
      hl = "SuperMarkdownInlineCode",
    },
    callouts = {
      enabled = true,
      border_char = "▍",
      types = {
        NOTE = { icon = "󰋽 ", title = "Note", hl = "SuperMarkdownCalloutNote" },
        TIP = { icon = "󰌶 ", title = "Tip", hl = "SuperMarkdownCalloutTip" },
        IMPORTANT = { icon = "󰅒 ", title = "Important", hl = "SuperMarkdownCalloutImportant" },
        WARNING = { icon = "󰀦 ", title = "Warning", hl = "SuperMarkdownCalloutWarning" },
        CAUTION = { icon = "󰳦 ", title = "Caution", hl = "SuperMarkdownCalloutCaution" },
        DANGER = { icon = "󰳦 ", title = "Danger", hl = "SuperMarkdownCalloutDanger" },
        TODO = { icon = "󰄱 ", title = "Todo", hl = "SuperMarkdownCalloutTodo" },
        INFO = { icon = "󰋽 ", title = "Info", hl = "SuperMarkdownCalloutInfo" },
        QUESTION = { icon = "󰋽 ", title = "Question", hl = "SuperMarkdownCalloutQuestion" },
        ABSTRACT = { icon = "󰨸 ", title = "Abstract", hl = "SuperMarkdownCalloutAbstract" },
        APPROVED = { icon = "󰄵 ", title = "Approved", hl = "SuperMarkdownCalloutApproved" },
        REJECTED = { icon = "󰀦 ", title = "Revision Requested", hl = "SuperMarkdownCalloutRejected" },
        AGENT = { icon = "󰚩 ", title = "Agent Directive", hl = "SuperMarkdownCalloutAgent" },
        DECISION = { icon = "󰌶 ", title = "Architectural Decision", hl = "SuperMarkdownCalloutDecision" },
        ASSUMPTION = { icon = "󰋽 ", title = "Assumption", hl = "SuperMarkdownCalloutAssumption" },
        SECURITY = { icon = "󰌾 ", title = "Security Notice", hl = "SuperMarkdownCalloutSecurity" },
        BREAKING = { icon = "󰀦 ", title = "Breaking Change", hl = "SuperMarkdownCalloutBreaking" },
        PERFORMANCE = { icon = "󰓅 ", title = "Performance SLO", hl = "SuperMarkdownCalloutPerformance" },
        RISK = { icon = "󰳦 ", title = "Risk & Mitigation", hl = "SuperMarkdownCalloutRisk" },
        RATIONALE = { icon = "󰈚 ", title = "Rationale & Context", hl = "SuperMarkdownCalloutRationale" },
        PROMPT = { icon = "󰞋 ", title = "LLM Prompt", hl = "SuperMarkdownCalloutPrompt" },
        REVIEW = { icon = "󰋽 ", title = "Human Review Note", hl = "SuperMarkdownCalloutReview" },
      },
    },
    tables = {
      enabled = true,
      auto_align = true,
      box_drawing = true,
      head_sep = "─",
      vertical = "│",
      corners = {
        top_left = "┌",
        top_mid = "┬",
        top_right = "┐",
        mid_left = "├",
        mid_mid = "┼",
        mid_right = "┤",
        bot_left = "└",
        bot_mid = "┴",
        bot_right = "┘",
      },
      hl = "SuperMarkdownTableBorder",
      header_hl = "SuperMarkdownTableHeader",
    },
    codeblocks = {
      enabled = true,
      border = true,
      border_char = "│",
      width = 60,
      show_language = true,
      language_icons = {
        lua = "󰢱 lua",
        python = "󰌠 python",
        java = " java",
        javascript = "󰌞 javascript",
        typescript = "󰛦 typescript",
        html = "󰌝 html",
        css = "󰌜 css",
        rust = "󰛦 rust",
        c = " c",
        cpp = " c++",
        go = "󰟓 go",
        bash = "󱆃 bash",
        sh = "󱆃 sh",
        zsh = "󱆃 zsh",
        json = " json",
        yaml = "󰡎 yaml",
        toml = "󰡎 toml",
        sql = "󰆼 sql",
        mermaid = "󰡷 mermaid",
        markdown = "󰍔 markdown",
      },
      hl = "SuperMarkdownCodeBlock",
      border_hl = "SuperMarkdownCodeBorder",
    },
    dividers = {
      enabled = true,
      char = "─",
      hl = "SuperMarkdownDivider",
    },
    links = {
      enabled = true,
      icon = "󰌹 ",
      hl = "SuperMarkdownLink",
    },
    risks = {
      enabled = true,
    },
    fluff = {
      enabled = true,
    },
    bdd = {
      enabled = true,
    },
  },

  -- Mermaid diagram options
  mermaid = {
    enabled = true,
    syntax = true, -- syntax highlight raw mermaid diagram text in buffer
    inline = true, -- automatically render diagram in line inside the active buffer
    disable_snacks_image = true, -- suppress snacks.image inline rendering on managed markdown buffers to prevent duplicate Mermaid PNGs
    conceal_code = false, -- optionally conceal raw mermaid code block lines
    renderer = "auto", -- "auto" (prefers termaid if installed, else internal), "termaid", "internal", "mmdc"
    termaid = {
      cmd = "termaid", -- command or path to termaid CLI (string, e.g. "termaid", "python3 -m termaid", or table { "python3", "-m", "termaid" })
      args = {}, -- optional extra CLI flags passed to termaid
      format = "styled-json", -- "styled-json" (preserves colors/tokens) or "text"
      arrow_style = "pointer", -- "pointer" (►), "triangle" (▶), "outline" (▷)
      padding_x = 2,
      padding_y = 1,
      gap = 2,
      width = nil, -- integer or nil (auto-fits buffer/window)
      ascii = false, -- use ASCII characters instead of Unicode box-drawing
      theme = nil, -- optional rich color theme
    },
    mmdc = {
      cmd = "mmdc", -- command or path to mmdc CLI (string, e.g. "mmdc", "npx -y @mermaid-js/mermaid-cli", or table)
      args = {}, -- optional extra CLI flags passed to mmdc
      theme = "dark", -- "dark", "light", "auto" (follows vim.o.background), "forest", "neutral", "default"
      background = "auto", -- "auto" (#1e1e2e for dark, #ffffff for light), "transparent", or any CSS hex color
      scale = 3, -- HiDPI scale factor passed to mmdc -s (3 = crisp high-res PNGs)
      width = nil, -- optional pixel width passed to mmdc -w
      height = nil, -- optional pixel height passed to mmdc -H
      config_file = nil, -- optional mermaid JSON config file passed to mmdc -c
      puppeteer_config = nil, -- optional puppeteer JSON config file passed to mmdc -p
      max_rows = 20, -- max terminal rows reserved for inline PNG diagrams
      max_cols = nil, -- max terminal cols (nil = auto-fit window width)
      output_dir = ".mmdc", -- project-local folder to save rendered PNG files (nil/false to use nvim cache dir)
      protocol = "auto", -- "auto" (kitty graphics protocol for ghostty/libghostty/kitty/wezterm), "kitty", "iterm2"
      terminals = { "wezterm", "ghostty", "kitty" }, -- terminals allowed to enable mmdc inline PNG rendering
    },
    backend = "auto", -- "auto" (wezterm/kitty/ghostty graphics or ascii), "wezterm", "kitty", "graphics", "ascii", "browser"
    api_url = "https://mermaid.ink/svg/",
    allow_cloud = false, -- privacy-first: opt-in to send diagrams to third-party api_url when local mmdc is unavailable
    theme = "neutral", -- "neutral" (subtle & muted), "dark", "default", "forest"
    cache_dir = vim.fn.stdpath("cache") .. "/super_markdown/mermaid",
    preview_win = {
      width = 0.85,
      height = 0.85,
      border = "rounded",
    },
  },

  -- Table of Contents (TOC) options
  toc = {
    picker = "auto", -- "auto" (prefers telescope > snacks > vim.ui.select), "telescope", "snacks", "ui_select"
    show_line_numbers = true,
    show_icons = true,
    sidebar = {
      width = 36,
      position = "right", -- "left" or "right"
      auto_close = false, -- keep open while toggled even when clicking or jumping
      auto_sync = true,   -- track active heading on cursor move
      auto_switch_buffer = true, -- automatically reload & sync TOC to the focused markdown document/window
      focus_on_open = true, -- focus sidebar on open
      scroll_to_top = true, -- when moving in sidebar, position heading at top of view (zt) instead of center (zz)
    },
  },

  -- Editing helpers
  tools = {
    smart_lists = true,    -- auto continue list on <CR>
    auto_link_paste = true, -- paste URL over selection -> [text](url)
    table_helpers = true,  -- table formatting and tab navigation
    auto_format_table = true, -- automatically format markdown tables on InsertLeave, <Tab>, and BufWritePre
  },

  -- Live Read-Only Side Preview Pane options
  preview_pane = {
    mode = "builtin",          -- "builtin" (native Neovim split) | "browser" (Carbonyl in Neovim split) | "external" (OS browser)
    position = "right",        -- "left" or "right"
    width = 0.5,               -- fraction of screen width (0.0-1.0) or fixed column count
    wrap = false,              -- keep 2D ASCII Mermaid diagrams & box tables intact without soft-wrap
    focus_on_open = false,     -- keep focus in editing window when toggling preview open
    auto_switch_buffer = true, -- automatically switch & reload preview pane when focusing another markdown buffer
    sync_scroll = true,        -- master toggle to enable/disable scroll sync
    sync_from_source = true,   -- sync preview pane when scrolling/moving in editable buffer
    sync_from_preview = true,  -- sync editable buffer when scrolling/moving in preview pane
    auto_refresh = true,       -- auto-reload external/AI file changes & update visual mode, preview, and TOC sidebar at intervals
    auto_refresh_interval = 1000, -- interval in milliseconds (default: 1000ms)
  },

  -- Markdown folding options
  folds = {
    enabled = true,
    mode = "toc",           -- "toc" (each header folds its own section so folding shows only TOC headers) or "tree"
    foldcolumn = "1",       -- "1", "2", "auto" ("0" to disable fold column)
    foldlevel = 99,        -- initial fold level: 99 opens all on open; 0 starts folded as TOC
    foldopen = "-",        -- gutter symbol for open fold
    foldclose = "+",       -- gutter symbol for closed fold
    foldsep = "│",         -- gutter symbol for open fold separator line
    foldtext = true,       -- styled foldtext with folder icon, heading icon, and line count
    enter_toggle = true,   -- press <CR> on a heading in Normal mode to fold/unfold its section
  },

  -- Spec-Driven Development (SDD) options
  spec = {
    enabled = true,
    auto_lint = false,     -- automatically publish spec lint diagnostics on BufWritePost
    lsp_hover = true,      -- attach lightweight in-process LSP for spec cross-reference hover & go-to-definition
  },

  -- Git Diff Visualization (human-friendly AI change review)
  diff = {
    base_ref = "index",          -- default diff base: "index" (Git staged index :0 = unreviewed queue), "HEAD", "merge-base", "checkpoint", or any git ref
    stage_on_accept = true,      -- when accepting a hunk in a git repo, stage it into git index (git apply --cached)
    auto_advance_on_triage = true, -- jump to next unreviewed hunk after accepting/reverting
    auto_checkpoint_on_dispatch = true, -- save review checkpoint automatically before sending directives to AI harness
    line_highlights = true,      -- subtle colorscheme-blended green/amber/red line backgrounds
    word_diff = true,            -- highlight exact changed words inside modified prose lines
    show_inline_deleted = true,  -- show previous/deleted lines inline as tinted ghost virtual lines
    max_ghost_lines = 12,        -- max ghost lines rendered inline per hunk before collapsing
  },

  -- Live Local Web Preview (real Mermaid.js SVGs + Git Diff in external browser, Neovim terminal split, or built-in split)
  web_preview = {
    port = 0,                    -- 0 = auto-pick available localhost port
    open_in = "external",        -- "external" (OS browser with crisp HiDPI vector SVGs) | "nvim" (Carbonyl in Neovim split) | "builtin" (native Neovim split preview)
    layout = "centered",         -- "centered" (1120px reading column) | "wide" (1480px) | "full" (100% full screen width)
    theme = "auto",              -- "auto" (follows vim.o.background) | "dark" | "light" | "sepia" | "solarized-light" | "nord" | "gruvbox" | "catppuccin" | "high-contrast"
    terminal_browser = "auto",   -- "auto" (detect carbonyl) | binary name or path
    terminal_browser_args = {},  -- extra CLI args passed to terminal browser (e.g. { "--fps=30", "--zoom=100" })
    split = "vsplit",            -- "vsplit" (right split) | "split" (bottom split) | "tab" | "float" | "only" (browser-only full window)
    split_width = 0.5,           -- fraction (0-1) or columns for vsplit
  },

  -- Focus Mode (Spotlight active block, dim others)
  focus = {
    enabled = false,       -- enable on startup (disabled by default)
    scope = "toc",         -- "toc" (focuses TOC heading section), "root", "section", or "block"
    dim_hl = "SuperMarkdownDimmed",
    priority = 250,        -- high priority to wash out syntax on dimmed lines
  },

  -- LLM Context Bundler & Prompt Generator options
  llm = {
    enabled = true,
    open_studio = true,    -- open interactive floating prompt studio on code/test/review generation
    include_linked_files = true, -- automatically inline referenced @impl/@test files in context bundle
    cmd = "auto",          -- CLI tool for direct dispatch ("auto", "claude -p", "gemini -p", "llm", etc.)
  },

  -- Direct AI Harness Dispatch options (REQ-09)
  harness = {
    transport = "auto",    -- "auto" | "callback" | "cli" | "tmux" | "terminal" | "clipboard"
    tmux_target = nil,     -- optional explicit tmux pane id (e.g. "%2"); nil auto-detects sibling agent pane
    terminal_match = nil,  -- optional substring to match Neovim terminal buffer name
    cli_cmd = nil,         -- optional argv table e.g. { "claude", "-p" } or { "agy" }
    callback = nil,        -- optional custom Lua function(payload)
    auto_enter = true,     -- press Enter after sending to tmux/terminal
  },

  -- Sticky Stacked Headers (Context Stack pinned at top of window while scrolling past headings)
  sticky = {
    enabled = false,      -- optional, enable via config or shortcut (<leader>mH / :SuperMarkdown sticky)
    mode = "stack",       -- "stack" (ancestor chain ending with last header) or "last" (compact 1-line last header)
    max_depth = 3,        -- max stacked parent headers shown at once (1-6; 1 shows only the last header)
    source_win = true,    -- show sticky header stack in markdown editor window
    preview_win = true,   -- show sticky header stack in live preview pane
    show_border = true,   -- show subtle bottom border under stacked headers
  },

  -- Keybindings (prefix-collision-free so which-key submenus open reliably)
  keymaps = {
    toggle_render = "<leader>mT",
    toggle_auto_render = "<leader>mA",
    toggle_scroll_sync = "<leader>mY",
    toggle_focus = "<leader>mf",
    toggle_skim = "<leader>mX",
    toggle_sticky = "<leader>mH",
    toggle_scroll_to_top = "<leader>mzT",
    eyeball = "<leader>mE",
    toggle_zen = "<leader>mzz",
    preview_pane = "<leader>mv",
    web_preview = "<leader>mW",
    web_preview_side = "<leader>mB",
    web_preview_only = "<leader>mO",
    web_preview_close = "<leader>mQ",
    open_vscode = "<leader>mC",
    toggle_editor = "<leader>me",
    reader_mode = "<leader>mV",
    auto_refresh = "<leader>ma",
    toc = "<leader>mo",
    toc_sidebar = "<leader>ms",
    mermaid_preview = "<leader>mp",
    toggle_mermaid_renderer = "<leader>mm",
    toggle_checkbox = "<leader>mx",
    format_table = "<leader>mtf",
    follow_link = "<leader>ml",
    preview_ref = "<leader>mK",
    fold_all = "<leader>mzM",
    unfold_all = "<leader>mzR",
    fold_toggle = "<leader>mza",
    spec_dashboard = "<leader>mSs",
    spec_pick = "<leader>mSp",
    spec_lint = "<leader>mSl",
    spec_new = "<leader>mSn",
    spec_status = "<leader>mSd",
    spec_invariants = "<leader>mSi",
    traceability = "<leader>mSt",
    review_session = "<leader>mrs",
    llm_context = "<leader>my",
    llm_code = "<leader>mgc",
    llm_tests = "<leader>mgt",
    llm_review = "<leader>mgr",
    run_block = "<leader>mR",
    diff_toggle = "<leader>mdd",
    diff_dashboard = "<leader>mdc",
    diff_split = "<leader>mds",
    diff_inline = "<leader>mdi",
    diff_checkpoint = "<leader>mdk",
    diff_base_toggle = "<leader>mdb",
    diff_base_picker = "<leader>mdB",
    diff_changed_only = "<leader>mD",
    diff_focus_changes = "<leader>mdF",
    hunk_accept = "<leader>mda",
    hunk_unstage = "<leader>mdu",
    hunk_revert = "<leader>mdx",
    section_accept = "<leader>mdA",
    section_revert = "<leader>mdX",
    stale_approval_diff = "<leader>mdS",
    harness_ask = "<leader>mgi",
    harness_send_directives = "<leader>mgd",
    next_change = "]c",
    prev_change = "[c",
    next_requirement = "]r",
    prev_requirement = "[r",
    next_question = "]q",
    prev_question = "[q",
    next_blocker = "]b",
    prev_blocker = "[b",
    next_task = "]t",
    prev_task = "[t",
    next_risk = "]w",
    prev_risk = "[w",
    next_fluff = "]a",
    prev_fluff = "[a",
    next_scenario = "]s",
    prev_scenario = "[s",
    next_review = "]k",
    prev_review = "[k",
    review_approve = "<leader>mra",
    review_question = "<leader>mrq",
    review_reject = "<leader>mrr",
    review_comment = "<leader>mrc",
    review_approve_all = "<leader>mrA",
    review_reject_all = "<leader>mrR",
    review_export = "<leader>mre",
    breadcrumb = "<leader>mb",
    help = "<leader>m?",
    cmd_join = "<leader>mcj",
    cmd_split = "<leader>mcs",
    cmd_toggle = "<leader>mct",
    cmd_split_bash = "<leader>mc\\",
    cmd_split_pwsh = "<leader>mc`",
    table_next = "<Tab>",
    table_prev = "<S-Tab>",
  },
}

local VALID_ENV_RENDERERS = {
  auto = true,
  termaid = true,
  internal = true,
  mmdc = true,
}

local function apply_env_overrides(opts)
  local env_renderer = vim.env.SUPER_MARKDOWN_RENDERER
  if type(env_renderer) == "string" and env_renderer ~= "" then
    local normalized = vim.trim(env_renderer):lower()
    if VALID_ENV_RENDERERS[normalized] then
      opts.mermaid = opts.mermaid or {}
      opts.mermaid.renderer = normalized
    end
  end

  local env_cache = vim.env.SUPER_MARKDOWN_CACHE_DIR
  if type(env_cache) == "string" and env_cache ~= "" then
    local root = vim.fn.expand(vim.trim(env_cache)):gsub("/+$", "")
    if root ~= "" then
      opts.mermaid = opts.mermaid or {}
      opts.mermaid.cache_dir = root .. "/super_markdown/mermaid"
    end
  end
  return opts
end

M.options = apply_env_overrides(vim.deepcopy(M.defaults))

function M.setup(user_opts)
  M.options = apply_env_overrides(vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), user_opts or {}))
end

return M
