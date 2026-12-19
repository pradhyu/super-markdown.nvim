if vim.g.loaded_super_markdown then
  return
end
vim.g.loaded_super_markdown = true

local subcommands = {
  toggle = function() require("super-markdown").toggle() end,
  focus = function(args) require("super-markdown").focus_toggle(nil, args and args[2]) end,
  focus_toggle = function(args) require("super-markdown").focus_toggle(nil, args and args[2]) end,
  zen = function() require("super-markdown").zen() end,
  zen_toggle = function() require("super-markdown").zen() end,
  preview = function() require("super-markdown").preview_pane() end,
  preview_pane = function() require("super-markdown").preview_pane() end,
  preview_builtin = function() require("super-markdown").preview_pane({ mode = "builtin" }) end,
  web = function() require("super-markdown").web_preview() end,
  web_preview = function() require("super-markdown").web_preview() end,
  web_side = function() require("super-markdown").web_preview_side() end,
  web_nvim = function() require("super-markdown").web_preview_nvim() end,
  web_only = function() require("super-markdown").web_preview_only() end,
  browser_only = function() require("super-markdown").web_preview_only() end,
  web_external = function() require("super-markdown").web_preview_external() end,
  web_mode = function(args) require("super-markdown").web_preview_mode(args and args[2]) end,
  web_layout = function(args) require("super-markdown").web_preview_layout(args and args[2]) end,
  web_theme = function(args) require("super-markdown").web_preview_theme(args and args[2]) end,
  vellum = function() require("super-markdown").web_preview_side() end,
  web_stop = function() require("super-markdown").web_preview_stop() end,
  web_close = function() require("super-markdown").web_preview_stop() end,
  web_kill = function() require("super-markdown").web_preview_stop() end,
  browser_kill = function() require("super-markdown").web_preview_stop() end,
  browse = function(args)
    local url = args and args[2] and table.concat(args, " ", 2) or nil
    if url and vim.trim(url) ~= "" then
      require("super-markdown").web_browse(url)
    else
      require("super-markdown").web_prompt_url()
    end
  end,
  web_open = function(args)
    local url = args and args[2] and table.concat(args, " ", 2) or nil
    if url and vim.trim(url) ~= "" then
      require("super-markdown").web_browse(url)
    else
      require("super-markdown").web_prompt_url()
    end
  end,
  browser = function() require("super-markdown").web_preview() end,
  browser_external = function() require("super-markdown").web_preview_external() end,
  vscode = function() require("super-markdown").open_vscode() end,
  vscode_new = function() require("super-markdown").open_vscode(nil, { new_window = true }) end,
  preview_only = function(args) require("super-markdown").reader_mode(args and args[2]) end,
  reader = function(args) require("super-markdown").reader_mode(args and args[2]) end,
  reader_mode = function(args) require("super-markdown").reader_mode(args and args[2]) end,
  toggle_editor = function() require("super-markdown").toggle_editor() end,
  hide_editor = function() require("super-markdown").hide_editor() end,
  show_editor = function() require("super-markdown").show_editor() end,
  preview_sync = function(args) require("super-markdown").preview_sync(args and args[2]) end,
  scroll_sync = function(args) require("super-markdown").preview_sync(args and args[2]) end,
  toggle_scroll_sync = function(args) require("super-markdown").preview_sync(args and args[2]) end,
  auto_render = function(args) require("super-markdown").auto_render(args and args[2]) end,
  toggle_auto_render = function(args) require("super-markdown").auto_render(args and args[2]) end,
  auto_refresh = function(args) require("super-markdown").auto_refresh(args and args[2]) end,
  render = function() require("super-markdown").render() end,
  clear = function() require("super-markdown").clear() end,
  reload = function() require("super-markdown").reload() end,
  toc = function() require("super-markdown").toc() end,
  toc_sidebar = function(args) require("super-markdown").toc_sidebar(args and args[2]) end,
  toc_sidebar_pos = function(args) require("super-markdown").toc_sidebar_pos(args and args[2]) end,
  toc_width = function(args) require("super-markdown").toc_sidebar_width(args and args[2]) end,
  toc_sidebar_width = function(args) require("super-markdown").toc_sidebar_width(args and args[2]) end,
  toc_top = function(args) require("super-markdown").set_scroll_to_top(args and args[2]) end,
  scroll_to_top = function(args) require("super-markdown").set_scroll_to_top(args and args[2]) end,
  sticky = function(args) require("super-markdown").sticky_toggle(args and args[2]) end,
  sticky_toggle = function(args) require("super-markdown").sticky_toggle(args and args[2]) end,
  sticky_last = function() require("super-markdown").sticky_mode("last") end,
  sticky_stack = function() require("super-markdown").sticky_mode("stack") end,
  sticky_enable = function() require("super-markdown").sticky_enable() end,
  sticky_disable = function() require("super-markdown").sticky_disable() end,
  mermaid = function() require("super-markdown").mermaid_preview() end,
  mermaid_preview = function() require("super-markdown").mermaid_preview() end,
  mermaid_export = function() require("super-markdown").mermaid_export() end,
  mermaid_buffer = function() require("super-markdown").mermaid_open_buffer() end,
  mermaid_open_buffer = function() require("super-markdown").mermaid_open_buffer() end,
  mermaid_renderer = function(args) require("super-markdown").set_mermaid_renderer(args and args[2]) end,
  mermaid_theme = function(args) require("super-markdown").set_mermaid_theme(args and args[2]) end,
  mermaid_select = function() require("super-markdown").select_mermaid_renderer() end,
  mermaid_toggle = function() require("super-markdown").toggle_mermaid_renderer() end,
  toggle_mermaid = function() require("super-markdown").toggle_mermaid_renderer() end,
  checkbox = function() require("super-markdown").checkbox_toggle() end,
  table_format = function() require("super-markdown").table_format() end,
  link = function() require("super-markdown").follow_link() end,
  preview_ref = function() require("super-markdown").preview_ref() end,
  hover = function() require("super-markdown").spec_hover() end,
  spec_hover = function() require("super-markdown").spec_hover() end,
  fold_all = function() require("super-markdown").fold_all() end,
  fold_toc = function() require("super-markdown").fold_toc() end,
  unfold_all = function() require("super-markdown").unfold_all() end,
  fold_toggle = function() require("super-markdown").fold_toggle() end,
  collapse_all = function() require("super-markdown").collapse_all() end,
  expand_all = function() require("super-markdown").expand_all() end,
  collapse_header = function(args) require("super-markdown").collapse_header(args and tonumber(args[2])) end,
  expand_header = function(args) require("super-markdown").expand_header(args and tonumber(args[2])) end,
  fold_more = function() require("super-markdown").fold_more() end,
  fold_less = function() require("super-markdown").fold_less() end,
  fold_level = function(args) require("super-markdown").fold_level(args and args[2]) end,
  spec_dashboard = function() require("super-markdown").spec_dashboard() end,
  spec_pick = function(args) require("super-markdown").spec_pick(args and args[2]) end,
  spec_lint = function() require("super-markdown").spec_lint() end,
  spec_clear_lint = function() require("super-markdown").spec_clear_lint() end,
  spec_new = function(args) require("super-markdown").spec_new(args and args[2]) end,
  spec_status = function() require("super-markdown").spec_status() end,
  llm_context = function(args) require("super-markdown").llm_context(nil, args and args[2] == "all") end,
  llm_code = function() require("super-markdown").llm_code() end,
  llm_tests = function() require("super-markdown").llm_tests() end,
  llm_review = function() require("super-markdown").llm_review() end,
  run_block = function() require("super-markdown").run_block() end,
  clear_runs = function() require("super-markdown").clear_runs() end,
  diff = function(args) require("super-markdown").diff_toggle(nil, args and args[2]) end,
  spec_diff = function(args) require("super-markdown").diff_toggle(nil, args and args[2]) end,
  diff_hud = function(args) require("super-markdown").diff_dashboard(nil, args and args[2]) end,
  diff_dashboard = function(args) require("super-markdown").diff_dashboard(nil, args and args[2]) end,
  diff_split = function(args) require("super-markdown").diff_split(nil, args and args[2]) end,
  diff_inline = function() require("super-markdown").diff_inline_toggle() end,
  checkpoint = function() require("super-markdown").diff_checkpoint() end,
  checkpoint_clear = function() require("super-markdown").diff_checkpoint_clear() end,
  diff_base = function() require("super-markdown").diff_base_toggle() end,
  diff_base_picker = function() require("super-markdown").diff_base_picker() end,
  diff_pick_base = function() require("super-markdown").diff_base_picker() end,
  changed_only = function(args)
    if args and args[2] then
      require("super-markdown").diff_focus_changes(nil, args[2])
    else
      require("super-markdown").diff_changed_only()
    end
  end,
  focus_changes = function(args) require("super-markdown").diff_focus_changes(nil, args and args[2]) end,
  hunk_accept = function() require("super-markdown").hunk_accept() end,
  hunk_stage = function() require("super-markdown").hunk_accept() end,
  hunk_unstage = function() require("super-markdown").hunk_unstage() end,
  hunk_revert = function() require("super-markdown").hunk_revert() end,
  section_accept = function() require("super-markdown").section_accept() end,
  section_stage = function() require("super-markdown").section_accept() end,
  section_revert = function() require("super-markdown").section_revert() end,
  stale_diff = function() require("super-markdown").stale_approval_diff() end,
  ask_ai = function(args)
    local instr = args and args[2] and table.concat(args, " ", 2) or nil
    require("super-markdown").harness_ask(nil, instr and { instruction = instr } or nil)
  end,
  send_directives = function() require("super-markdown").harness_send_directives() end,
  next_change = function() require("super-markdown").next_change() end,
  prev_change = function() require("super-markdown").prev_change() end,
  next_req = function() require("super-markdown").next_requirement() end,
  prev_req = function() require("super-markdown").prev_requirement() end,
  next_question = function() require("super-markdown").next_question() end,
  prev_question = function() require("super-markdown").prev_question() end,
  next_blocker = function() require("super-markdown").next_blocker() end,
  prev_blocker = function() require("super-markdown").prev_blocker() end,
  next_task = function() require("super-markdown").next_task() end,
  prev_task = function() require("super-markdown").prev_task() end,
  next_risk = function() require("super-markdown").next_risk() end,
  prev_risk = function() require("super-markdown").prev_risk() end,
  next_fluff = function() require("super-markdown").next_fluff() end,
  prev_fluff = function() require("super-markdown").prev_fluff() end,
  next_scenario = function() require("super-markdown").next_scenario() end,
  prev_scenario = function() require("super-markdown").prev_scenario() end,
  next_review = function() require("super-markdown").next_review() end,
  prev_review = function() require("super-markdown").prev_review() end,
  skim = function() require("super-markdown").skim() end,
  skim_toggle = function() require("super-markdown").skim_toggle() end,
  eyeball = function() require("super-markdown").eyeball() end,
  eyeball_hud = function() require("super-markdown").eyeball_hud() end,
  review_approve = function() require("super-markdown").review_approve() end,
  review_question = function(args) require("super-markdown").review_question(nil, args and args[2]) end,
  review_reject = function(args) require("super-markdown").review_reject(nil, args and args[2]) end,
  review_comment = function(args) require("super-markdown").review_comment(nil, args and args[2]) end,
  review_approve_all = function() require("super-markdown").review_approve_all() end,
  review_reject_all = function(args) require("super-markdown").review_reject_all(nil, args and args[2]) end,
  review_export = function() require("super-markdown").review_export() end,
  prompt_export = function() require("super-markdown").prompt_export() end,
  review_session = function() require("super-markdown").review_session() end,
  invariants = function() require("super-markdown").spec_invariants() end,
  spec_invariants = function() require("super-markdown").spec_invariants() end,
  traceability = function() require("super-markdown").traceability() end,
  breadcrumb = function() require("super-markdown").breadcrumb() end,
  help = function(args) require("super-markdown").help(args and args[2]) end,
  cmd_join = function(_, opts)
    local s = opts and opts.range ~= 0 and opts.line1 or nil
    local e = opts and opts.range ~= 0 and opts.line2 or nil
    require("super-markdown").cmd_join(nil, s, e)
  end,
  cmd_split = function(args, opts)
    local s = opts and opts.range ~= 0 and opts.line1 or nil
    local e = opts and opts.range ~= 0 and opts.line2 or nil
    require("super-markdown").cmd_split(nil, s, e, args and args[2])
  end,
  cmd_toggle = function(args, opts)
    local s = opts and opts.range ~= 0 and opts.line1 or nil
    local e = opts and opts.range ~= 0 and opts.line2 or nil
    require("super-markdown").cmd_toggle(nil, s, e, args and args[2])
  end,
}

vim.api.nvim_create_user_command("SuperMarkdown", function(opts)
  local cmd = opts.fargs[1] or "toggle"
  local fn = subcommands[cmd]
  if fn then
    fn(opts.fargs, opts)
  else
    vim.notify("SuperMarkdown: Unknown subcommand '" .. cmd .. "'", vim.log.levels.ERROR)
  end
end, {
  range = true,
  nargs = "*",
  complete = function(_, line)
    local words = vim.split(line, "%s+")
    if #words <= 2 then
      local matches = {}
      for name, _ in pairs(subcommands) do
        if vim.startswith(name, words[2] or "") then
          table.insert(matches, name)
        end
      end
      table.sort(matches)
      return matches
    elseif #words == 3 then
      local sub = words[2]
      if sub == "toc_sidebar" or sub == "toc_sidebar_pos" or sub == "reader" or sub == "reader_mode" or sub == "preview_only" then
        local opts = { "left", "right", "flip" }
        local matches = {}
        for _, opt in ipairs(opts) do
          if vim.startswith(opt, words[3] or "") then
            table.insert(matches, opt)
          end
        end
        return matches
      elseif sub == "toc_width" or sub == "toc_sidebar_width" then
        local opts = { "reset", "28", "36", "48", "60", "+4", "-4" }
        local matches = {}
        for _, opt in ipairs(opts) do
          if vim.startswith(opt, words[3] or "") then
            table.insert(matches, opt)
          end
        end
        return matches
      elseif sub == "focus" or sub == "focus_toggle" then
        local opts = { "toggle", "on", "off", "toc", "root", "section", "block", "changes" }
        local matches = {}
        for _, opt in ipairs(opts) do
          if vim.startswith(opt, words[3] or "") then
            table.insert(matches, opt)
          end
        end
        return matches
      elseif sub == "sticky" or sub == "sticky_toggle" then
        local opts = { "last", "stack", "on", "off" }
        local matches = {}
        for _, opt in ipairs(opts) do
          if vim.startswith(opt, words[3] or "") then
            table.insert(matches, opt)
          end
        end
        return matches
      elseif sub == "focus_changes" or sub == "changed_only" or sub == "diff" or sub == "diff_split" or sub == "diff_hud" then
        local opts = { "HEAD", "index", "merge-base", "checkpoint", "off" }
        local ok_df, spec_diff = pcall(require, "super-markdown.spec.diff")
        if ok_df and spec_diff.list_git_branches then
          for _, br in ipairs(spec_diff.list_git_branches(nil, { non_blocking = (#vim.api.nvim_list_uis() > 0) }) or {}) do
            table.insert(opts, br)
          end
        end
        local matches = {}
        for _, opt in ipairs(opts) do
          if vim.startswith(opt, words[3] or "") then
            table.insert(matches, opt)
          end
        end
        return matches
      elseif sub == "auto_render" or sub == "toggle_auto_render" then
        local opts = { "toggle", "on", "off" }
        local matches = {}
        for _, opt in ipairs(opts) do
          if vim.startswith(opt, words[3] or "") then
            table.insert(matches, opt)
          end
        end
        return matches
      elseif sub == "preview_sync" or sub == "scroll_sync" or sub == "toggle_scroll_sync" then
        local opts = { "cycle", "both", "source", "preview", "off" }
        local matches = {}
        for _, opt in ipairs(opts) do
          if vim.startswith(opt, words[3] or "") then
            table.insert(matches, opt)
          end
        end
        return matches
      elseif sub == "auto_refresh" then
        local opts = { "toggle", "on", "off", "500", "1000", "2000" }
        local matches = {}
        for _, opt in ipairs(opts) do
          if vim.startswith(opt, words[3] or "") then
            table.insert(matches, opt)
          end
        end
        return matches
      elseif sub == "mermaid_renderer" then
        local opts = { "auto", "termaid", "internal", "mmdc" }
        local matches = {}
        for _, opt in ipairs(opts) do
          if vim.startswith(opt, words[3] or "") then
            table.insert(matches, opt)
          end
        end
        return matches
      elseif sub == "mermaid_theme" then
        local opts = { "toggle", "dark", "light", "auto", "forest", "neutral", "default" }
        local matches = {}
        for _, opt in ipairs(opts) do
          if vim.startswith(opt, words[3] or "") then
            table.insert(matches, opt)
          end
        end
        return matches
      elseif sub == "web_mode" then
        local opts = { "nvim", "builtin", "external", "cycle" }
        local matches = {}
        for _, opt in ipairs(opts) do
          if vim.startswith(opt, words[3] or "") then
            table.insert(matches, opt)
          end
        end
        return matches
      elseif sub == "web_layout" then
        local opts = { "centered", "wide", "full", "cycle" }
        local matches = {}
        for _, opt in ipairs(opts) do
          if vim.startswith(opt, words[3] or "") then
            table.insert(matches, opt)
          end
        end
        return matches
      elseif sub == "web_theme" then
        local opts = { "auto", "dark", "light", "sepia", "solarized-light", "nord", "gruvbox", "catppuccin", "high-contrast", "cycle" }
        local matches = {}
        for _, opt in ipairs(opts) do
          if vim.startswith(opt, words[3] or "") then
            table.insert(matches, opt)
          end
        end
        return matches
      elseif sub == "cmd_split" or sub == "cmd_toggle" then
        local opts = { "bash", "pwsh", "powershell" }
        local matches = {}
        for _, opt in ipairs(opts) do
          if vim.startswith(opt, words[3] or "") then
            table.insert(matches, opt)
          end
        end
        return matches
      end
    end
  end,
  desc = "SuperMarkdown command suite",
})
