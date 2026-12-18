# super-markdown.nvim (Specification & Architecture)

> **Vision**: The premier, all-in-one Markdown powerhouse for Neovim. Combines high-fidelity in-buffer live rendering, native terminal Mermaid diagram compilation and preview, an instant Telescope & Snacks TOC search engine, intelligent table formatting, and fluid note-taking mechanics into a blazing-fast, pure-Lua plugin.

---

## 1. Executive Summary & Motivations

### 1.1 The Markdown Dilemma in Neovim
Markdown is the lingua franca of documentation, research, task tracking, technical specifications, and knowledge management. However, the existing Neovim markdown ecosystem suffers from fragmentation:

| Existing Plugin                | Strengths                    | Critical Limitations                                                                                                                      |
| :----------------------------- | :--------------------------- | :---------------------------------------------------------------------------------------------------------------------------------------- |
| `render-markdown.nvim`         | In-buffer extmark rendering  | ❌ No Mermaid diagram rendering<br>❌ No Telescope TOC outline<br>❌ No table navigation/auto-formatter                                   |
| `iamcco/markdown-preview.nvim` | Full HTML/Mermaid preview    | ❌ Out-of-editor experience (external browser)<br>❌ Heavy Node.js/Yarn build step<br>❌ Disconnects editing from reading                 |
| `markview.nvim`                | Visual in-buffer decorations | ❌ Heavy performance overhead on large files<br>❌ Fragile Treesitter queries across updates<br>❌ No diagram preview engine              |
| `3rd/image.nvim`               | Terminal image rendering     | ❌ Requires Luarocks/C Magick bindings<br>❌ Scrolling artifacts & high crash potential<br>❌ No markdown-specific diagram workflows |

### 1.2 The Solution: `super-markdown.nvim`
`super-markdown.nvim` unifies the modern markdown experience into a cohesive, zero-friction plugin designed to look gorgeous, operate asynchronously, and feel native to Neovim:

1. **Same-Buffer Live Rendering & Preview**:
   - In-buffer visual enhancement using Neovim extmarks, virtual lines, and conceal.
   - Heading banners, level icons, and subtle background highlights.
   - Interactive checkboxes (`[ ]`, `[x]`, `[-]`, `[/]`, `[!]`, `[?]`) with single-keystroke cycling.
   - Obsidian & GitHub callouts/admonitions (`[!NOTE]`, `[!TIP]`, `[!WARNING]`, `[!CAUTION]`, `[!IMPORTANT]`, `[!TODO]`).
   - Clean Box-Drawing table borders (`┌─┬─┐`, `│ │ │`, `├─┼─┤`, `└─┴─┘`).
   - Fenced code blocks with language badges and border frames.
   - Elegant horizontal dividers and concealed markdown link styling.
   - Instant toggle (`:SuperMarkdown toggle`) with zero delay.

2. **Full Mermaid Diagram Rendering Engine**:
   - Detects ````mermaid` fenced blocks across the buffer.
   - **Kitty Graphics Protocol Integration**: Native terminal rendering for Kitty, Ghostty, WezTerm terminals.
   - **Async Compiler & Image Pipeline**: Asynchronously renders diagram to SVG/PNG using local CLI (`mmdc`) or fast API (`mermaid.ink`) with SHA-256 disk caching.
   - **Floating Diagram Preview Popup** (`:SuperMarkdown mermaid_preview`): Floating terminal/image popup displaying rendered diagrams with high clarity.
   - **Zero-Dependency ASCII Fallback**: Built-in ASCII flowchart generator when offline or in legacy terminals.

3. **High-Speed TOC Viewer & Telescope Search**:
   - **Telescope Heading Finder** (`:SuperMarkdown toc`):
     - Hierarchical tree display with level icons and indented nesting.
     - Live fuzzy search across all document headings.
     - Real-time line preview with contextual cursor jump.
   - **Universal Fallback**: Automatic support for `snacks.picker`, `fzf-lua`, or `vim.ui.select` when Telescope is not installed.
   - **Document Outline Sidebar** (`:SuperMarkdown toc_sidebar`): Collapsible floating sidebar for persistent document navigation.

4. **Productivity & Authoring Tools**:
   - **Table Formatter & Navigator**: Auto-align column widths and delimiters; `<Tab>` / `<S-Tab>` cell jumping.
   - **Smart List Continuation**: Automatically continues unordered (`- `, `* `) and ordered (`1. `) lists; deletes prefix on blank double-enter.
   - **Smart Link Follow & Paste**: `gx` opens external URLs in browser or local markdown links in Neovim; pasting URLs over selected text automatically creates `[selection](url)`.

5. **Human-in-the-Loop AI Harness Review Loop**:
   - **Delta-First Review & Git Index Staging Queue**: Default diff base against Git Index (`:0`) treats staged changes as "already reviewed" and unstaged deltas as your unreviewed queue. Accept/stage individual hunks (`<leader>mda`) or entire sections (`<leader>mdA`), unstage (`<leader>mdu`), revert (`<leader>mdx` / `<leader>mdX`), set local review checkpoints (`<leader>mdk`), fold unchanged sections (`<leader>mD`), or focus **only** changes against `HEAD` or any git branch (`<leader>mdF`).
   - **Zero Copy-Paste Targeted Edits**: Visually select any paragraph or diff hunk and press `<leader>mgi` to auto-checkpoint and send an exact `file:Lstart-Lend` directive straight to your AI harness.
   - **Multi-Surface Diff Mirroring**: Rich histogram + word-level diffs mirror seamlessly into the Live Preview Pane (Reader Mode) and Live Browser Preview (with branch selector and Changes-Only toggle).

6. **AI Agent Spec Eyeballing & Human Review Engine**:
   - As Markdown becomes the new code for specification-driven agent workflows, humans must quickly verify, review, and eyeball agent-generated files.
   - **Interactive Spec Eyeballer & Scorecard HUD** (`:SuperMarkdown eyeball` / `<leader>mE`): Bird's-eye metrics, read/skim times, readiness scorecard, and interactive section review table (`<CR>`, `a`, `r`, `q`, `s`, `e`).
   - **Executive Skim / X-Ray Mode** (`:SuperMarkdown skim` / `<leader>msm`): Dims paragraph prose, letting structural headings, tables, BDD scenarios, callouts, and diagrams pop for 10x-speed reviews.
   - **AI Boilerplate & Fluff Radar**: Identifies and dims conversational chatbot filler (`"Certainly!"`, `"Without further ado"`).
   - **Critical Hazard Radar** (`]w` / `[w`): Flags destructive operations (`rm -rf`, `DROP TABLE`, `kill -9`), hardcoded credentials, security bypasses, and breaking changes.
   - **Acceptance Criteria & BDD Scenarios** (`]s` / `[s`): Formatted badges for Given / When / Then steps and `AC-*` codes.
   - **Full Human Review Lifecycle**: Stamp section approvals (`<leader>mra`), rejections (`<leader>mrr`), agent directives (`<leader>mrq`), human review comments (`<leader>mrc`), approve all (`<leader>mrA`), and export compiled review feedback prompts (`<leader>mre`).
   - **Zero-Overhead Spec Statusline**: `require("super-markdown").statusline()` for real-time spec telemetry in statusline/winbar.

---

## 2. Architecture & Module Design

```
super-markdown.nvim/
├── lua/
│   └── super-markdown/
│       ├── init.lua             # Plugin entrypoint, setup, prefix-safe buffer keymaps, reload
│       ├── config.lua           # Options, highlight groups, default keymaps
│       ├── highlights.lua       # Colorscheme-blended editorial, diff, and spec highlight groups
│       ├── folds.lua            # Cross-view AST/heading folding (Normal & Visual range)
│       ├── preview_pane.lua     # Live read-only side preview pane, Reader Mode & diff mirroring
│       ├── web_preview.lua      # Live browser preview (Mermaid.js, branch diff & Changes-Only)
│       ├── sticky.lua           # Window-bounded sticky stacked / compact last-header float
│       ├── focus.lua            # Active block / TOC / section / changes-only spotlight dimmer
│       ├── skim.lua             # Executive Skim / X-Ray prose dimmer
│       ├── zen.lua              # Reading Focus split zoom & restore
│       ├── statusline.lua       # Zero-overhead spec & diff queue statusline telemetry
│       ├── help.lua             # Context-aware floating shortcut reference popup
│       ├── render/              # In-buffer rendering engine (extmarks & conceal)
│       │   ├── init.lua         # Buffer lifecycle, event debouncing, toggle state
│       │   ├── headings.lua     # Editorial typographic heading hierarchy & spec badges
│       │   ├── checkboxes.lua   # Checkbox icons, colors, interactive toggler
│       │   ├── callouts.lua     # Admonitions / callout bars and icons
│       │   ├── tables.lua       # Box-drawing table rendering
│       │   ├── codeblocks.lua   # Code block headers, language badges, borders
│       │   ├── divider.lua      # Horizontal rule dividers
│       │   ├── links.lua        # Concealed links and icon badges
│       │   ├── breadcrumb.lua   # Active heading breadcrumb HUD
│       │   ├── spec_tags.lua    # Spec requirement / AC badges
│       │   ├── bdd.lua          # Given / When / Then scenario badges
│       │   ├── fluff.lua        # AI boilerplate & ambiguity radar
│       │   └── risks.lua        # Critical hazard & destructive op radar
│       ├── mermaid/             # Mermaid diagram compilation & preview engine
│       │   ├── init.lua         # Block scanner, snacks.image suppression, inline rendering
│       │   ├── compiler.lua     # Async compilation (CLI / HTTP API / disk cache)
│       │   ├── mmdc.lua         # Local mmdc CLI + SVG-to-PNG rasterization zoom pipeline
│       │   ├── graphics.lua     # Kitty / Ghostty / WezTerm terminal graphics protocol
│       │   ├── termaid.lua      # Termaid styled-json 2D terminal diagram integration
│       │   ├── preview.lua      # Floating preview window (zoom/pan, Before↔After diff)
│       │   └── ascii.lua        # Pure-Lua fallback ASCII renderer
│       ├── toc/                 # Table of Contents engine
│       │   ├── init.lua         # Heading scanner, diff/approval badges & hierarchy builder
│       │   ├── telescope.lua    # Telescope extension & picker
│       │   ├── snacks.lua       # Snacks.picker integration
│       │   ├── sidebar.lua      # Docked auto-switching outline sidebar
│       │   └── picker.lua       # Universal picker dispatcher
│       ├── spec/                # AI Spec Review, Diff & Verification Suite
│       │   ├── diff.lua         # Histogram + word diff, git index staging, branch focus, HUD
│       │   ├── checkpoint.lua   # Per-file review checkpoints & approval-drift hashes
│       │   ├── review_session.lua # Interactive Spec Review Cockpit HUD
│       │   ├── review.lua       # Human approve/reject/question/comment directives
│       │   ├── analyzer.lua     # Document metrics, section rollups & linter
│       │   ├── eyeball.lua      # Spec Eyeballer & Readiness Scorecard HUD
│       │   ├── invariants.lua   # Domain entity & contract invariant validator
│       │   ├── traceability.lua # Requirement-to-code/test traceability matrix
│       │   ├── lsp.lua          # In-process Neovim LSP for spec cross-reference hover & definition
│       │   └── navigation.lua   # Semantic ]c / ]r / ]q / ]b / ]t / ]w / ]a / ]s / ]k jumps
│       ├── llm/                 # AI Harness & Context Bundler
│       │   ├── init.lua         # Context bundler & implementation/test/review prompts
│       │   └── harness.lua      # Direct AI harness dispatch + auto-checkpointing
│       └── tools/               # Editing utilities
│           ├── checkbox.lua     # Checkbox toggle logic
│           ├── list.lua         # Smart list auto-continuation
│           ├── table.lua        # Table formatter and cell jumper
│           ├── link.lua         # Link follower & code reference preview
│           ├── runner.lua       # Executable code block runner
│           └── cmd_format.lua   # Multiline Bash/PowerShell command split & join
├── plugin/
│   └── super-markdown.lua       # Global :SuperMarkdown commands & tab completions
├── tests/
│   ├── run_all.lua              # Core plugin & UI regression suite
│   ├── test_diff_suite.lua      # Rich diff, git staging, branch focus & sticky suite
│   ├── test_ai_review_loop.lua  # Checkpoints, approval drift & harness dispatch suite
│   ├── test_spec_review_suite.lua # Cockpit, invariants & traceability suite
│   ├── test_web_preview.lua     # Live browser preview & diff API tests
│   ├── test_mermaid_parity.lua  # Mermaid renderer parity tests
│   ├── test_performance.lua     # Non-blocking git/mermaid & UI responsiveness perf suite
│   └── test_spec_lsp_and_tools.lua # Spec LSP hover/def, env vars, smart paste & cheatsheet suite
├── examples/
│   └── showcase.md              # Demonstration markdown document
├── README.md                    # User documentation & installation guide
└── SPEC.md                      # This specification
```

---

## 3. Detailed Component Specifications

### 3.1 In-Buffer Rendering Engine (`render/`)
- **Namespaces**:
  All extmarks use a dedicated namespace `vim.api.nvim_create_namespace("super_markdown_render")`.
  Clearing extmarks during re-render is instantaneous (`nvim_buf_clear_namespace`).
- **Event Debouncing**:
  Rendering triggers on `BufEnter`, `BufWinEnter`, `InsertLeave`, and debounced `TextChanged` (default 80ms).
  While in Insert mode on the active line, conceal is suspended on that line (`concealcursor = ""` or cursorline unhide) so editing remains completely natural and predictable.
- **Headings (`render.headings.style = "editorial"` | `"minimal"`)**:
  - Editorial typographic hierarchy (default) differentiates heading levels visually via structural rules and typographic weight:
  - H1: `┃ ` + `󰲡 ` + bold framed banner (`┏━━━┓` / `┗━━━┛`) + full tinted background (`SuperMarkdownH1`)
  - H2: `▌ ` + `󰲣 ` + bold title + double-rule underline (`═══`) + tinted background (`SuperMarkdownH2`)
  - H3: `▎ ` + `󰲥 ` + colored title + accented underline (`───`) + subtle tint (`SuperMarkdownH3`)
  - H4: `󰲧 ` + bold-italic colored title (`SuperMarkdownH4`)
  - H5: `󰲩 ` + italic colored title (`SuperMarkdownH5`)
  - H6: `󰲫 ` + subtle colored title (`SuperMarkdownH6`)
- **Checkboxes**:
  - `[ ]` -> `󰄱 ` (`SuperMarkdownCheckboxUnchecked`)
  - `[x]` / `[X]` -> `󰄵 ` (`SuperMarkdownCheckboxChecked`)
  - `[-]` -> `󰡖 ` (`SuperMarkdownCheckboxCanceled`)
  - `[/]` -> `󰄰 ` (`SuperMarkdownCheckboxProgress`)
  - `[!]` -> `󰀦 ` (`SuperMarkdownCheckboxImportant`)
  - `[?]` -> `󰋽 ` (`SuperMarkdownCheckboxQuestion`)
- **Callouts**:
  Matches `> [!TYPE] Title`:
  - `NOTE`: `󰋽 Note` (Blue/Cyan)
  - `TIP`: `󰌶 Tip` (Green)
  - `IMPORTANT`: `󰅒 Important` (Purple)
  - `WARNING`: `󰀦 Warning` (Yellow/Orange)
  - `CAUTION` / `DANGER`: `󰳦 Caution` (Red)
  - `TODO`: `󰄱 Todo` (Teal)
  - `QUESTION`: `󰋽 Question` (Magenta)
  Virtual line prefix `▍ ` added to all subsequent quote lines.

### 3.2 Mermaid Diagram Engine (`mermaid/`)
- **Block Parsing**:
  Scans buffer for lines starting with ```` ```mermaid ```` to ```` ``` ````.
- **Cache Management**:
  Hash of diagram code: `sha256(diagram_code)`.
  Cache location: `vim.fn.stdpath("cache") .. "/super_markdown/mermaid/"`.
  If cached PNG exists, skip network/CLI and display immediately.
- **Compilation Cascade**:
  1. Local CLI: Check for `mmdc` executable in `$PATH`.
  2. Cloud API: Async HTTPS POST to `https://mermaid.ink/svg/<base64>` or `kroki.io` using `vim.system({"curl", ...})`.
  3. Image conversion: Uses `/usr/bin/magick` (or `rsvg-convert`) to convert SVG to high-res PNG.
  4. Text / ASCII Engines:
     - **Termaid Engine** (`renderer = "termaid"` or `"auto"`): When `termaid` is installed, uses `termaid --format styled-json` for A* edge-routed 2D terminal diagrams with live extmark style mapping (`node`, `edge`, `arrow`, `label`, `edge_label`, `subgraph`) across 18 Mermaid diagram types.
     - **Internal Engine** (`renderer = "internal"`): Pure-Lua standalone engine with zero dependencies, upgraded with true 2D multi-branch horizontal (`LR` / `RL`) flowcharts, decision diamonds, and relationship routing.
     - **Dynamic Switcher**: Toggle engines at runtime with `:SuperMarkdown mermaid_renderer [auto|termaid|internal]` or press `t` in the preview popup.
- **Display Modes**:
  - **Inline Status Extmark**: Displays `󰡷 [Mermaid: Ready | Press <leader>mp to preview]` above diagram.
  - **Floating Preview Window (`<leader>mp`)**:
    - Supports runtime vector-sharp SVG-to-PNG rasterization zoom (`resvg`, `rsvg-convert`, or ImageMagick) up to 600% with pan (`hjkl`) and high-res `.mmdc/` export (`S`).
    - **SVG Text Fidelity (`htmlLabels: false`)**: Native SVG rasterizers (`rsvg-convert`, `resvg`, ImageMagick) do not render HTML `<foreignObject>` elements that Mermaid emits by default for flowchart/class/state labels. SVG compilation automatically passes a Mermaid config with `htmlLabels: false` so pure SVG `<text>` nodes are generated, and falls back to Chromium-rendered `mmdc` PNG if `<foreignObject>` is still detected.
    - Fallback: Formatted Termaid / ASCII diagram rendered in floating window with syntax highlighting.
    - Keymap inside preview: `+/-` zoom, `hjkl` pan, `S` save high-res PNG, `t` cycle renderer, `o` open in external viewer, `q` close.
- **Known Plugin Conflict — `snacks.image` Double Rendering**:
  - In distributions such as LazyVim / Omarchy where `snacks.nvim`'s `snacks.image` module is enabled by default, `snacks.image` independently hooks Markdown buffers and renders ```` ```mermaid ```` blocks inline as Kitty-graphics PNGs.
  - When combined with `super-markdown.nvim`'s inline Mermaid renderer (Termaid, Internal, or `mmdc`), this causes **duplicate rendering** (e.g., a Termaid diagram immediately followed by a `snacks.image` PNG on the same block).
  - **Resolution**: `super-markdown.nvim` automatically suppresses `snacks.image` inline document rendering on managed Markdown buffers (`mermaid.disable_snacks_image = true` by default) by disabling `Snacks.image.config.doc.inline`, marking `vim.b[bufnr].snacks_image_attached = true`, and cleaning any existing `snacks.image` autocmds/namespaces/placements on attach and inline render. Users who prefer `snacks.image` can set `mermaid.disable_snacks_image = false`.

### 3.3 TOC Viewer & Telescope Integration (`toc/`)
- **Heading Extraction**:
  Traverses buffer lines or Treesitter markdown AST.
  Extracts: line number, level (1-6), title text, anchor slug.
- **Telescope Picker**:
  - Formatted display:
    ```
    󰲡 Architecture Overview             [L14]
      󰲣 In-Buffer Rendering Pipeline    [L45]
        󰲥 Extmarks & Virtual Lines      [L82]
      󰲣 Mermaid Diagram Engine          [L110]
    ```
  - Custom displayer with icons and indentation.
  - Live buffer previewer centered on heading location.
  - `<CR>` jumps to heading, folds unfold automatically (`zv`).
- **Fallback Picker**:
  Gracefully selects `Snacks.picker.select` or `vim.ui.select` if Telescope is not installed.
- **Sidebar Outline**:
  Toggleable right/left split or floating window displaying the hierarchy.

### 3.4 Editing Utilities (`tools/`)
- `toggle_checkbox()`:
  Cycles current line or visual selection through checkbox states.
- `smart_list_enter()`:
  Insert mode `<CR>` handler. Preserves indent and bullet; cleans empty bullet on consecutive Enter.
- `format_table()`:
  Calculates maximum width per column, reformats all cells with uniform padding, preserves column alignment markers.
- `follow_link()`:
  Detects `[text](target)` under cursor.
  If `target` begins with `http://` or `https://`, opens via `xdg-open` / browser.
  If `target` is a file path (e.g. `./notes.md`), opens in Neovim buffer.

### 3.5 Cross-View Expand & Collapse Synchronization (`folds.lua`)
- **Three-Surface Synchronization**:
  Expand and collapse operates like a surround text object synchronized across the **TOC Sidebar**, the **Edit Markdown View**, and the **Live Preview Pane**.
- **Tree-Aware Hierarchical Collapsing**:
  - Headings calculate their subtree descendants; collapsing a parent heading in the sidebar hides its children and displays a `▸ ` prefix with count badge `⋯ (+N)`.
  - Expanding restores the subtree with `▾ ` prefix.
- **Universal Vim Fold Mappings**:
  - `za` / `<Space>`: Toggle fold under cursor across sidebar, edit view, and preview.
  - `zc` / `-`: Collapse heading and children across all active views.
  - `zo` / `+`: Expand heading across all active views.
  - `zM`: Collapse all sections across all three views.
  - `zR`: Expand all sections across all three views.
  - `zm`: Fold more (decrease fold level across all views).
  - `zr`: Fold less (increase fold level across all views).
  - **Visual-Mode Range Folding**: Visually select across multiple sections and press `za` / `<leader>mza` (toggle), `zc` / `-` (collapse), `zo` / `+` (expand), or `<Space>` (in preview/sidebar) to fold or unfold every heading inside the selected range across all three views.
  - `<CR>` in preview pane: Context-aware toggle on headings, jump-to-source on body text.

### 3.6 Sticky Stacked Headers, TOC Scroll-to-Top & Dynamic Document Focus (`sticky.lua` & `sidebar.lua`)
- **Dynamic Document Focus & Auto-Switching (`auto_switch_buffer = true`)**:
  The docked TOC sidebar automatically stays open and reloads itself to display the table of contents of whichever markdown document enters focus (`BufEnter` / `WinEnter`), resolving splits and preview panes to their respective markdown source. Collapsed heading state is isolated per buffer so collapsing in file A never bleeds into file B.
- **Scroll-to-Top Option**:
  When navigating in TOC sidebar, target heading snaps directly to window row 0 (`zt`) rather than centering (`zz`), allowing users to read down from the start of the section. Toggleable on the fly with `z` or `Z`.
- **Sticky Stacked Headers (`sticky.lua`)**:
  - As the user scrolls past parent headings in the editor or live preview pane, ancestor headings remain pinned at the top of the window in a context float, always preserving the last/deepest active header (marked with `▸ `).
  - **Display Modes**: `"stack"` (ancestor chain up to `max_depth`, default) or `"last"` (compact 1-line active header), toggleable via `<leader>mH` or `:SuperMarkdown sticky [last|stack|on|off]`, `:SuperMarkdown sticky_last`, `:SuperMarkdown sticky_stack`.
  - **Strict Buffer-Window Bounds & Lifecycle Safety**:
    - Opens floats with `noautocmd = true` plus a re-entrancy guard and orphan-float sweep so duplicate untracked floats can never leak across splits.
    - Tracks `WinResized`, `WinScrolled` (all scrolled windows), `BufEnter`, `FileType`, `TabEnter`, `Zen` toggle, and `preview_pane.refresh()`, immediately closing floats when a window switches to a non-markdown buffer or rejecting floating target windows.
    - Disables `wrap` and truncates UTF-8/Nerd Font heading lines to fit within target `win_w` with `…`, and clamps stacked height + bottom border (`{ "", "", "", "", "", "─", "", "" }`) strictly within `win_h` (always leaving at least 1 buffer row visible, or closing when `win_h < 2`).
  - Interactive click / `<CR>` jumps directly to any stacked parent heading.
- **Deep 6-Level Hierarchy (`examples/showcase.md`)**:
  Full H1 through H6 hierarchy supports progressive collapsing and expanding via `zm` (fold more) and `zr` (fold less).

### 3.7 Human-in-the-Loop AI Harness Review Loop (Delta Review, Git Staging & Direct Dispatch)
> **Core Goal**: Enable a human reviewer to rapidly read, understand, and review Markdown specs maintained by an AI harness, triage changes hunk-by-hunk or section-by-section, request targeted edits without leaving Neovim, and re-review **only** what changed without boiling the ocean.

- **Git Index Staging Queue & Multi-Base Diff Engine (`spec/diff.lua`)**:
  - **Default Base = Git Index (`diff.base_ref = "index"`)**: Compares working tree against staged Git index (`:0`) so staged hunks drop out of the unreviewed queue while unstaged edits remain highlighted.
  - **Rich Diff Visualization**: Uses a Histogram + indent-heuristic line diff engine paired with hybrid similarity word-level prose diffing (UTF-8 safe tokenization, `snake_case` segment precision, adjacent phrase coalescing, clean whitespace trimming), semantic hunk classification, colorscheme-blended green/amber/red/blue highlights, inline deleted ghost lines (`<leader>mdi`), intelligent rendered side-by-side diff split (`<leader>mds`), and an upgraded Diff Review HUD (`<leader>mdc`).
  - **Intelligent Side-by-Side Diff (`<leader>mds`)**:
    - **4-State Semantic Visual Hierarchy**: Distinguishes **in-place wording edits** (`~ ` sign, calm low-contrast neutral-amber `SuperMarkdownDiffSplitChangeLine` on both panes with surgical red `SuperMarkdownDiffSplitChangeOldWord` on left and green `SuperMarkdownDiffSplitChangeNewWord` on right) from **pure additions** (`+ `, green `SuperMarkdownDiffSplitAddLine`), **pure deletions** (`- `, red `SuperMarkdownDiffSplitDelLine` paired with muted `diff:╱` diagonal `SuperMarkdownDiffSplitFiller` on the opposite pane), and **cross-hunk relocated/moved lines** (`⇄ `, cool blue `SuperMarkdownDiffSplitMoveLine` with compact `⇄ L<n>` origin/destination badges).
    - **Sub-Hunk Monotonic DP Alignment & Reflow Detection**: Aligns lines inside multi-line `change` hunks via Needleman-Wunsch monotonic DP scored by hybrid multiset token Dice + character bigram Dice (handling typos like `# Configuraton` → `# Configuration`, short lines, and table rows, while leaving genuinely unrelated 1-to-1 replacements as delete + add). Detects hard-wrapped **prose paragraph reflows** (`~reflow`) and diffs the flattened cross-line token stream so only changed words are highlighted.
    - **Native `diffopt` & Wrapped-Row Horizontal Alignment**: Automatically configures `internal,filler,closeoff,indent-heuristic,algorithm:histogram,linematch:60,inline:word` (gracefully falling back on older Neovim versions and restoring the user's original `diffopt` on close), sets `wrap`, `linebreak`, `breakindent`, and symmetric `signcolumn = "yes"` on both panes, and runs `balance_split_heights` (`nvim_win_text_height` + dedicated `NS_SPLIT_ALIGN` spacer padding, updated on live edits and `WinResized`, cleared on close) so paired lines stay horizontally aligned across wrapped prose and rendered headings/tables.
    - **Interactive Split Controls**: Left-pane bindings include `w` (toggle ignore-whitespace live across both `diffthis` and extmarks), `f` (toggle unchanged context folds `zM`/`zR`), `b` (base picker), `A`/`X`/`u` (hunk accept/revert/unstage), `<C-j>`/`<C-k>` or `]c`/`[c` (synced hunk jump), and `q`/`<Esc>` (clean close).
  - **Hunk & Section Triage**: Accept & stage hunk into Git index (`<leader>mda`, `git apply --cached` when `stage_on_accept = true`), unstage hunk back to unreviewed queue (`<leader>mdu`), revert hunk (`<leader>mdx`), accept/stage entire section (`<leader>mdA`), revert entire section (`<leader>mdX`), and auto-advance to the next unreviewed hunk (`auto_advance_on_triage = true`).
  - **Base Cycling & Branch Picker**: Cycle `index ➔ HEAD ➔ checkpoint` (`<leader>mdb`) or pick any git branch, `merge-base`, commit, index, `HEAD`, or local checkpoint (`<leader>mdB` / `:SuperMarkdown diff_base_picker`).
- **Incremental Review Checkpoints & Auto-Checkpointing (`spec/checkpoint.lua`)**:
  - Persist a local per-file snapshot in Neovim cache (`<leader>mdk`) so you can diff against **`Since Last Review`** across multiple AI rounds before committing.
  - When `diff.auto_checkpoint_on_dispatch = true` (default), dispatching a prompt via `llm/harness.lua` automatically snapshots a checkpoint beforehand so the AI's next edit round is cleanly isolated.
- **Focus ONLY Changes vs HEAD or Branch (`<leader>mdF`) & Changed-Only View (`<leader>mD`)**:
  - `<leader>mD` folds unchanged sections across Editor, Live Preview Pane, TOC Sidebar, and Review Cockpit.
  - `<leader>mdF` / `:SuperMarkdown focus_changes [ref|off]` lets you choose `HEAD` or any git branch, folds unchanged sections, and enables `focus.lua`'s `"changes"` scope to dim unchanged prose while keeping diff hunks (+ context) and changed section headings bright.
- **Approval Drift Detection & Stale Approval Diff (`<leader>mdS`)**:
  - Record a content hash and snapshot per `APPROVED` section.
  - If an AI harness modifies an already-`APPROVED` section, automatically flag its TOC/heading badge as **`STALE`** and let the reviewer press `<leader>mdS` (`:SuperMarkdown stale_diff`) to inspect the exact diff since that section was approved.
- **Live Preview Pane & Browser Diff Mirroring (`preview_pane.lua`, `web_preview.lua`)**:
  - `preview_pane.refresh_diff()` mirrors active diff highlights, signs, and ghost lines into the Live Preview / Reader Mode buffer (with `<leader>md*` review keymaps available directly in Reader Mode).
  - `web_preview.lua` exposes a branch/base selector dropdown (`/api/diff_base`), a **"Changes Only"** filter toggle with changed-section indicators, theme-matched Mermaid rendering, syntax highlighting, and code block copy buttons.
- **Review Cockpit & Statusline Telemetry (`review_session.lua`, `statusline.lua`)**:
  - Review Cockpit supports `[A]` Stage Section, `[b]` Base Picker, `[f]` Changed-Only filter, `[d]` Dispatch to AI, and base/delta counters.
  - Statusline displays active diff base and unreviewed/total hunk counts (e.g., `󰜥 Idx:2/5`).
- **Live "What the AI Just Changed" Digest**:
  - When `auto_refresh` reloads a disk modification written by an AI harness, display a compact, non-blocking notification/HUD digest (e.g., `AI updated 2 sections (+14 / -3, 1 diagram changed) · press ]c to jump`).
- **Direct AI Harness Dispatch (Zero Copy-Paste Targeted Edits)**:
  - Extend `llm/init.lua` with a pluggable **Harness Transport** (`tmux` pane target, Neovim terminal job, CLI command such as `super-harness` / `agy` / `claude` / `codex`, or custom Lua callback).
  - From any visual selection, section, or diff hunk, press `<leader>mgi` to dispatch the exact `file:start-end` anchor + section context + instruction directly to the active AI harness, or `<leader>mgd` to send all pending `[?]` / `REJECTED` / review directives.
- **Visual Mermaid Before/After Diff**:
  - When a ```` ```mermaid ```` block changes relative to `HEAD` or the last review checkpoint, allow `<leader>mp` to toggle **Before ↔ After** rendered diagrams so architectural changes can be verified visually.

```mermaid
flowchart LR
    AI["AI Harness Edits Spec"] -->|Auto-Reload + Digest| Diff["Changed-Only View (<leader>mD)"]
    Diff -->|Accept Hunk <leader>mda| CP["Checkpoint (<leader>mdk)"]
    Diff -->|Ask Change <leader>mgi| AI
    CP -->|Edit After Approve| Drift["STALE APPROVAL Radar"]
```

> [!QUESTION] @agent: Should `<leader>mdk` (Set Checkpoint) also offer an optional auto-stage (`git add -p`) mode when the user is ready to commit?

---

## 4. Keybindings & User Experience

> **Prefix-Safe Keybindings**: Buffer-local keymaps automatically omit `nowait = true` on any key sequence that is a prefix of other keymaps (`<leader>md`, `<leader>mr`, `<leader>ms`, `<leader>mz`) so `which-key` submenus and multi-key chords remain accessible.

### 4.1 Core Rendering, Navigation & Authoring

| Mode          | Keymap                      | Command                                       | Description                                                             |
| :------------ | :-------------------------- | :-------------------------------------------- | :---------------------------------------------------------------------- |
| Normal        | `<leader>mT`                | `:SuperMarkdown toggle`                       | Toggle in-buffer rendering                                              |
| Normal        | `<leader>mv` / `<leader>mV` | `:SuperMarkdown preview` / `reader_mode`      | Toggle Live Preview Pane / Enter Reader Mode                            |
| Normal        | `<leader>mW` / `<leader>mB` | `:SuperMarkdown web_preview`                  | Open Live Browser Preview / Side-by-Side Browser Preview                |
| Normal        | `<leader>mo` / `<leader>ms` | `:SuperMarkdown toc` / `toc_sidebar`          | Open TOC Picker / Toggle TOC Sidebar                                    |
| Normal        | `<leader>mH`                | `:SuperMarkdown sticky [last\|stack]`         | Toggle Sticky Stacked Headers (or switch compact `last` / `stack` mode) |
| Normal        | `<leader>mf` / `<leader>mX` | `:SuperMarkdown focus` / `skim`               | Toggle Focus Mode / Executive Skim Mode                                 |
| Normal        | `<leader>mzz`               | `:SuperMarkdown zen`                          | Toggle Reading Focus Zoom                                               |
| Normal        | `<leader>mp` / `<leader>mm` | `:SuperMarkdown mermaid` / `mermaid_renderer` | Preview Mermaid diagram / Cycle renderer                                |
| Normal        | `<leader>mx`                | `:SuperMarkdown checkbox_toggle`              | Toggle/cycle checkbox under cursor                                      |
| Normal        | `<leader>mtf`               | `:SuperMarkdown table_format`                 | Auto-format current Markdown table                                      |
| Normal        | `<leader>ml` / `<leader>mK` | `:SuperMarkdown link` / `preview_ref`         | Follow link / Peek linked file or spec cross-reference                  |
| Normal        | `K` / `gd`                  | `:SuperMarkdown hover` (in-process LSP)       | Live Spec LSP hover card & go-to-definition (`REQ-*`, `@impl`, `#slug`) |
| Normal        | `<leader>m?`                | `:SuperMarkdown help`                         | Open colorful context-aware shortcut cheatsheet                         |
| Visual        | `p`                         | (smart link paste)                            | Wrap visual selection in `[selection](url)` when pasting a URL          |
| Normal/Visual | `za` / `zc` / `zo`          | `:SuperMarkdown fold_*`                       | Toggle / collapse / expand folds (line or visual range) across views    |
| Insert        | `<CR>`                      | (smart list enter)                            | Auto-continue list bullet / number                                      |
| Normal/Insert | `<Tab>` / `<S-Tab>`         | `:SuperMarkdown table_next` / `table_prev`    | Jump to next / previous table cell                                      |

### 4.2 Diff Triage & AI Harness Review Loop (`<leader>md*`, `<leader>mg*`)

| Mode          | Keymap                        | Command                                            | Description                                                               |
| :------------ | :---------------------------- | :------------------------------------------------- | :------------------------------------------------------------------------ |
| Normal        | `<leader>mdd`                 | `:SuperMarkdown diff`                              | Toggle Git Spec change highlights                                         |
| Normal        | `<leader>mdc`                 | `:SuperMarkdown diff_hud`                          | Open Agent Spec Changes & Review HUD                                      |
| Normal        | `<leader>mds`                 | `:SuperMarkdown diff_split`                        | Toggle intelligent 4-state side-by-side diff (`w` ws-ignore, `f` fold)    |
| Normal        | `<leader>mdi`                 | `:SuperMarkdown diff_inline`                       | Toggle inline deleted/previous ghost lines                                |
| Normal        | `<leader>mdk`                 | `:SuperMarkdown checkpoint`                        | Set local review checkpoint (`Since Last Review`)                         |
| Normal        | `<leader>mdb`                 | `:SuperMarkdown diff_base`                         | Cycle diff base (`index ➔ HEAD ➔ checkpoint`)                             |
| Normal        | `<leader>mdB`                 | `:SuperMarkdown diff_base_picker`                  | Pick diff base (Index / HEAD / merge-base / Branch / Commit / Checkpoint) |
| Normal        | `<leader>mD`                  | `:SuperMarkdown changed_only`                      | Toggle Changed-Only view (fold unchanged sections)                        |
| Normal        | `<leader>mdF`                 | `:SuperMarkdown focus_changes [ref]`               | Focus ONLY changes vs `HEAD` or chosen Git branch (fold + dim unchanged)  |
| Normal        | `<leader>mda` / `<leader>mdu` | `:SuperMarkdown hunk_accept` / `hunk_unstage`      | Stage/accept hunk into Git index / Unstage hunk back to queue             |
| Normal        | `<leader>mdx`                 | `:SuperMarkdown hunk_revert`                       | Revert hunk under cursor to diff base                                     |
| Normal        | `<leader>mdA` / `<leader>mdX` | `:SuperMarkdown section_accept` / `section_revert` | Stage/accept or revert all hunks in current section                       |
| Normal        | `<leader>mdS`                 | `:SuperMarkdown stale_diff`                        | Inspect exact diff since section was approved (Approval Drift)            |
| Normal/Visual | `<leader>mgi` / `<leader>mgd` | `:SuperMarkdown ask_ai` / `send_directives`        | Dispatch targeted edit / pending review directives to AI harness          |
| Normal        | `]c` / `[c`                   | `:SuperMarkdown next_change` / `prev_change`       | Jump to next / previous changed hunk                                      |

---

## 5. Summary
`super-markdown.nvim` delivers an uncompromising, modern markdown environment for Neovim: combining native terminal graphics, in-buffer visual elegance, and lightning-fast search navigation into a cohesive, robust package.

---

## 6. System Requirements & Implementation Traceability

### 6.1 Core Functional Requirements

**REQ-01**: In-Buffer Visual Extmark Rendering
High-fidelity rendering of headings, checkboxes, callouts, and tables directly inside the active buffer.
- @impl: lua/super-markdown/render/init.lua:1
- @test: tests/run_all.lua:130

**REQ-02**: Terminal Mermaid Compilation & Preview
Dual-engine Mermaid rendering with Termaid styled extmarks and pure-Lua fallback.
- @impl: lua/super-markdown/mermaid/init.lua:1
- @test: tests/test_mermaid_parity.lua:1

**REQ-03**: Interactive Human Spec Review Cockpit
Floating step-by-step HUD stepper walking through sections with git diffs, review badges, and single-key approvals.
- @impl: lua/super-markdown/spec/review_session.lua:1
- @test: tests/test_spec_review_suite.lua:170

**REQ-04**: Domain Entity & Contract Invariant Validator
Cross-section invariant checker verifying endpoint consistency, database tables, and environment variables.
- @impl: lua/super-markdown/spec/invariants.lua:1
- @test: tests/test_spec_review_suite.lua:90

**REQ-05**: Bidirectional Traceability Matrix
Real-time coverage matrix mapping requirements and acceptance criteria to repository code and test files.
- @impl: lua/super-markdown/spec/traceability.lua:1
- @test: tests/test_spec_review_suite.lua:140

**REQ-06**: Incremental Review Checkpoints (`Since Last Review`)
Per-file local review snapshots enabling diffing against the human's last review checkpoint rather than only `git HEAD`, plus per-hunk accept/revert.
- @impl: lua/super-markdown/spec/checkpoint.lua:1
- @test: tests/test_ai_review_loop.lua:1

**REQ-07**: Changed-Only View (Auto-Fold Unchanged Sections)
Single-key filter across editor, preview pane, TOC sidebar, and Review Cockpit that folds unchanged sections so humans only review AI-modified deltas.
- @impl: lua/super-markdown/spec/diff.lua:1
- @test: tests/test_ai_review_loop.lua:1

**REQ-08**: Section Approval Drift Detection
Content-hash tracking on `APPROVED` sections that automatically flags `STALE APPROVAL` if an AI harness edits a previously approved section.
- @impl: lua/super-markdown/spec/checkpoint.lua:1
- @test: tests/test_ai_review_loop.lua:1

**REQ-09**: Direct AI Harness Dispatch & Directive Loop
Pluggable harness transport (`tmux`, Neovim terminal, CLI, or Lua callback) to send targeted visual-selection/section/hunk edit requests and pending review directives directly to an AI harness without clipboard copy-paste.
- @impl: lua/super-markdown/llm/harness.lua:1
- @test: tests/test_ai_review_loop.lua:1

**REQ-10**: Visual Mermaid Before/After Diff
Rendered Before ↔ After toggle inside `<leader>mp` for modified Mermaid blocks relative to `HEAD` or the last review checkpoint.
- @impl: lua/super-markdown/mermaid/preview.lua:1
- @test: tests/test_ai_review_loop.lua:1

**REQ-11**: Live AI-Change Digest on Disk Reload
Compact non-blocking summary toast/HUD when `auto_refresh` detects external AI harness writes, reporting changed sections, line deltas, and modified diagrams.
- @impl: lua/super-markdown/spec/diff.lua:1
- @test: tests/test_ai_review_loop.lua:1

**REQ-12**: Git Index Staging Queue, Section Triage & Branch Focus Changes
Histogram line diff + similarity-paired word diff defaulting to Git Index (`:0`) with per-hunk/per-section staging (`<leader>mda`/`<leader>mdA`), unstaging (`<leader>mdu`), reverting (`<leader>mdx`/`<leader>mdX`), branch/base picker (`<leader>mdB`), stale approval diff (`<leader>mdS`), and Focus ONLY Changes (`<leader>mdF`).
- @impl: lua/super-markdown/spec/diff.lua:1
- @test: tests/test_diff_suite.lua:1

**REQ-13**: Window-Bounded Sticky Stacked Headers & Compact Last-Header Mode
Sticky context header float supporting `"stack"` and `"last"` modes (`<leader>mH`), strictly clamped to target window width and height (UTF-8 truncation, `wrap = false`, `WinResized` sync, `noautocmd = true` orphan prevention).
- @impl: lua/super-markdown/sticky.lua:1
- @test: tests/test_diff_suite.lua:305

**REQ-14**: Editorial Typographic Heading Hierarchy & Visual-Mode Range Folding
Editorial heading rules/weights (`style = "editorial"`) and visual-mode (`x`) cross-view range folding across Editor, Live Preview Pane, and TOC Sidebar.
- @impl: lua/super-markdown/render/headings.lua:1
- @test: tests/run_all.lua:1191

**REQ-15**: Live Preview Pane & Browser Diff/Branch Review
Mirror active diff highlights/ghost lines into Live Preview Pane (with `<leader>md*` review bindings) and expose branch selector + Changes-Only toggle in Live Browser Preview.
- @impl: lua/super-markdown/web_preview.lua:1
- @test: tests/test_web_preview.lua:1

**REQ-16**: Intelligent 4-State Side-by-Side Diff (`<leader>mds`)
Side-by-side rendered Markdown diff distinguishing in-place wording edits (`~ ` + calm change tint + surgical old/new word pills), pure adds (`+ `), pure deletes (`- ` + `diff:╱` filler), and cross-hunk moved lines (`⇄ `), powered by monotonic DP sub-hunk alignment (hybrid token + bigram similarity), prose reflow cross-line word diffing, `histogram`/`linematch`/`inline:word` `diffopt` save/restore, `w`/`f` split toggles, and `nvim_win_text_height` wrapped-row horizontal alignment balancing.
- @impl: lua/super-markdown/spec/diff.lua:1023
- @impl: lua/super-markdown/highlights.lua:268
- @test: tests/test_diff_suite.lua:617

**REQ-17**: Live In-Process LSP Hover & Go-to-Definition for Spec Cross-References
Zero-dependency pure-Lua Neovim LSP server (`super-markdown`) providing `textDocument/hover` (`K` / `:SuperMarkdown hover`) and `textDocument/definition` (`gd`) for requirement IDs (`REQ-*`, `AC-*`), `@impl:`/`@test:` code links, `#heading-anchor` section previews, and declared environment variables.
- @impl: lua/super-markdown/spec/lsp.lua:1
- @test: tests/test_spec_lsp_and_tools.lua:74

**REQ-18**: Environment Overrides, Smart Link Paste & Colorful Shortcut Cheatsheet
Respects `SUPER_MARKDOWN_RENDERER` and `SUPER_MARKDOWN_CACHE_DIR`, supports Visual-mode `p` smart URL wrapping (`[selection](url)`), and provides a theme-adapted colorful shortcut cheatsheet (`<leader>m?` / `:SuperMarkdown help`).
- @impl: lua/super-markdown/config.lua:427
- @impl: lua/super-markdown/tools/link.lua:242
- @impl: lua/super-markdown/help.lua:1
- @test: tests/test_spec_lsp_and_tools.lua:30

### 6.2 Review Audit Directives

- [x] Integrate full pure-Lua Termaid parser
- [x] Implement AST-aware heading folding & Visual-mode range folding (`REQ-14`)
- [x] Implement incremental Review Checkpoints & Changed-Only View (`REQ-06`, `REQ-07`)
- [x] Implement Direct AI Harness Dispatch & Approval Drift Radar (`REQ-08`, `REQ-09`)
- [x] Implement Git Index staging queue, section triage & Focus Changes vs Branch (`REQ-12`)
- [x] Enforce strict window bounds & orphan prevention on Sticky Stacked Headers (`REQ-13`)
- [x] Mirror diff review into Live Preview Pane & Live Browser Preview (`REQ-15`)
- [x] Implement intelligent 4-state Side-by-Side Diff with sub-hunk alignment, reflow/move detection & wrapped-row balancing (`REQ-16`)
- [x] Implement live LSP hover for spec cross-references (`REQ-17`)
- [x] Ensure background git diff subcommands never block the UI thread during editing (`tests/test_performance.lua`)
- [?] Should `harness.transport = "auto"` prefer `tmux` over a Neovim split terminal when both are open?

### 6.3 Environment & System Invariants

| Variable                   | Description                                                              | Default    |
| :------------------------- | :----------------------------------------------------------------------- | :--------- |
| `SUPER_MARKDOWN_RENDERER`  | Override active diagram renderer (`auto`, `termaid`, `internal`, `mmdc`) | `auto`     |
| `SUPER_MARKDOWN_CACHE_DIR` | Filesystem cache root for compiled diagrams                              | `~/.cache` |
