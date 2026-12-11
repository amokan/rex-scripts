-- An example Rex config (~/.config/rex/init.lua) that sets up every workflow
-- in this repository.
--
-- Setting up a workflow
--
--   1. Copy its module into Rex's config folder, next to init.lua:
--        cp reviews/review.lua ~/.config/rex/
--      Each block below names its module in require("...").
--   2. Copy its block from this file into ~/.config/rex/init.lua, and change
--      the values marked CHANGE to your own. The folders, workspace names and
--      ticket IDs here are examples.
--   3. Run `rex config reload`. A typo in a setting name stops the reload with
--      "unknown option", so you know the setting wasn't used.
--   4. Try it with the dry run shown at the top of its block. Dry runs print
--      what would happen and don't open a Claude session.
--
-- Some workflows use another one. pr_inbox needs the reviews block, and
-- support_inbox needs the launch block. Each block says what it needs.
--
-- Keys
--
--   Every key here is a sequence: press ctrl+space, let go, then the second
--   key (ctrl+space>r is ctrl+space, then r). No two are the same. With these
--   bindings ctrl+space alone no longer reaches the terminal. If you need it,
--   use another first key, or single keys such as "alt+cmd+r", but check them
--   against macOS's own shortcuts (alt+cmd+d shows and hides the Dock). Every
--   action is also in the command palette (⌘⇧P) under "Claude:".
--
-- Settings shown commented out are optional; the value shown is the default
-- unless the comment says it's an example.
--
-- Rex runs these actions with only the system folders on PATH. Homebrew's
-- folders, /usr/local/bin, ~/.local/bin and ~/bin are always added. If gh,
-- claude or mise is somewhere else, give its folder in `path`.


-- reviews (review.lua) --------------------------------------------------------
--
-- Press a key, pick a GitHub PR, and Claude reviews it in its own Rex session,
-- in a git worktree at the PR's head. Your checkout and its uncommitted work
-- are never touched.
--
-- Needs: gh (logged in: `gh auth status`), git, Claude Code, and a checkout
-- of the PR's repository under project_roots whose origin is that repository.
-- Try:   rex do claude_review pr=OWNER/REPO#123 dry_run=true

require("review").setup{
  key = "ctrl+space>r",                -- Claude: Review PR…

  -- CHANGE: the folders that hold your git checkouts.
  project_roots = { "~/code" },
  -- project_depth = 4,                -- how many folders deep to look in them

  -- How Claude starts: `<command> --model <model> <flags> '<prompt>'`.
  -- command = "claude",               -- or a wrapper script
  model = "opus",                      -- leave out for Claude's default
  -- flags = "--effort high",          -- example

  -- Claude's first message. {url} is the PR link. To use your own review
  -- skill, put it here, e.g. "/my-review {url}".
  prompt = "Review the pull request {url}",

  -- Optional: a different prompt for some repositories. Each rule is
  -- { "owner/repo", prompt }, * matches anything, and the first match wins.
  -- prompts = { { "myorg/legacy-*", "Review {url}. It's legacy code; skip style nits." } },

  -- Added after the prompt, so Claude leaves your checkout alone. {checkout}
  -- is the checkout's folder; false leaves the note out.
  -- worktree_note = "(You're in a worktree of {checkout} at the PR head. That checkout has my own work in progress, so don't change it.)",

  -- Optional: a command run in the checkout (not the worktree) before Claude
  -- starts, e.g. to start the databases the tests need. Same rule format as
  -- prompts. Claude starts even if the command fails.
  setup = {
    { "myorg/api", "docker compose up -d db" },   -- example
  },

  -- Optional: helper Claudes a reviewer (or you) can open in a tab of the
  -- review's session with `rex do claude_side name=<name>`, e.g. one that has
  -- access to production data. `command` is typed into a shell in `dir`.
  side_sessions = {
    data = { dir = "~/code/data-tools", command = "claude" },   -- example
  },

  -- The PRs the picker lists: "me" (those that request your review by name)
  -- or "all" (also those that request one of your teams).
  -- scope = "me",
  -- clipboard = { "pbpaste" },        -- prints the clipboard; e.g. { "wl-paste" } on Linux
  -- path = { "~/.local/share/mise/shims" },   -- example: more folders to find commands in

  -- Optional: unattended reviews (`claude_review auto=true`), which the PR
  -- inbox's auto_review starts. The first message, more claude arguments (a
  -- list: each item is one argument), and environment variables for Claude.
  -- Allow only the one command that posts, and make that command refuse
  -- anything but a comment review. Auto runs also get REX_PR_AUTO_LOG, the
  -- file where they record what they did, which the PR inbox reads.
  -- auto_prompt = "/my-review {url} unattended",
  -- auto_flags = { "--allowedTools", "Bash(~/bin/post-review.sh:*)" },
  -- auto_env = { POST_DRY_RUN = "1" },
  -- auto_env_rules = { { "acme/api", { POST_DRY_RUN = "0" } } },   -- example: post for this repo only
  -- Optional: a long-running Claude that checks each unattended review's
  -- draft before it posts. Auto runs start it, and get its name as
  -- REX_PR_SUPERVISOR.
  -- supervisor = { prompt = "/my-supervisor", dir = "~/code",
  --                flags = { "--allowedTools", "Bash(~/bin/approve.sh:*)" } },
}


-- launch (launch.lua) ---------------------------------------------------------
--
-- Opens a Claude session for whatever is on the clipboard (a PR link, a
-- ticket ID, a Slack thread...), or for an investigation you pick from a
-- list. Each item gets its own Rex session; opening the same item again goes
-- back to it.
--
-- Needs: Claude Code. The PR route below also needs the reviews block.
-- Try:   rex do claude_open text="TKT-123" dry_run=true

require("launch").setup{
  open_key = "ctrl+space>o",           -- Claude: Open from Clipboard…
  investigate_key = "ctrl+space>i",    -- Claude: Start Investigation…

  -- CHANGE: where sessions start. Each workspace is a folder and the command
  -- typed into a shell there. Claude's first message is typed in once Claude
  -- says it's ready, so a command that can't take a prompt, such as
  -- `mise run claude`, still works.
  workspaces = {
    support = { dir = "~/code/support-tools", command = "mise run claude" },
    data = { dir = "~/code/data-tools", command = "claude --model opus" },
    notes = { dir = "~/notes", command = "claude --model opus" },
    api = { dir = "~/code/api", command = "claude --model opus" },
  },

  -- CHANGE: what to do with the clipboard. Routes are tried in order, and
  -- the first whose `match` is found in the clipboard text wins.
  --
  --   match      a Lua pattern, not a regular expression: write . as %. and
  --              - as %-. In the other fields, {0} is the whole match and
  --              {1}, {2}... are the parts in ( ).
  --   workspace  where to open it; a list ({ "a", "b" }) asks which
  --   prompt     Claude's first message
  --   choices    instead of prompt: { title, prompt } pairs to pick from
  --   label      the session's name, and what makes two items the same
  --              item (default "{0}")
  --   action     instead of a workspace: hand the match to another action,
  --              as its argument `arg`
  routes = {
    -- A PR link goes to the reviews workflow.
    { match = "https://github%.com/[%w._-]+/[%w._-]+/pull/%d+", action = "claude_review", arg = "pr" },

    -- A support ticket ID: pick what to do with it.
    {
      match = "(TKT%-%d+)", workspace = "support", label = "{1}",
      choices = {
        { title = "Look into {1}", prompt = "Look at Front ticket `{1}` and tell me what it's about." },
        { title = "Draft a reply to {1}", prompt = "Look at Front ticket `{1}` and help me draft a reply. Don't send it." },
      },
    },

    -- A Slack thread: pick which workspace to open it in.
    {
      match = "https://[%w-]+%.slack%.com/archives/[%w]+/p(%d+)%S*", workspace = { "notes", "support" },
      label = "slack {1}", prompt = "Look at this Slack thread and break down what it's asking: {0}",
    },

    -- A Linear ticket ID.
    { match = "(ENG%-%d+)", workspace = "api", label = "{1}", prompt = "Look at Linear ticket `{1}`." },
  },

  -- Optional: investigation templates. Each input is asked for in turn, and
  -- {name} in the label and prompt is its answer. An input with window = true
  -- offers time windows ("the last hour") and fills in the start time in each
  -- of `timezones`. `workspace` is one workspace name here, not a list.
  investigations = {
    {
      title = "Debug a customer project", workspace = "data",
      inputs = {
        { name = "ref", title = "Project ref" },
        { name = "issue", title = "What's wrong?" },
        { name = "window", window = true },
      },
      label = "inv {ref}",
      prompt = "/debug-project Project `{ref}`: {issue}. Look at {window}.",
    },
    -- A template with its own key, and an input picked from a list.
    {
      title = "Plan a block of time", workspace = "notes", key = "ctrl+space>t",
      inputs = { { name = "time", title = "How much time do you have?",
                   choices = { "the next hour", "the next 2 hours", "the rest of the day" } } },
      label = "plan-time",
      prompt = "/plan-time {time}",
    },
    -- A summary of the work log (worklog.lua, below), by a skill of yours.
    {
      title = "Summarize my work log", workspace = "notes", key = "ctrl+space>l",
      inputs = { { name = "span", title = "Which span?",
                   choices = { "this week", "last week", "this month", "this quarter" } } },
      label = "worklog",
      prompt = "/worklog summary {span}",
    },
  },

  -- Time zones for investigation windows: { name, hours from UTC }.
  timezones = { { "UTC", 0 } },        -- e.g. { { "UTC", 0 }, { "New York", -5 } }
  -- The windows offered: { id, seconds, words }. Default: 15 minutes, 1 hour,
  -- 6 hours, 24 hours and 7 days.
  -- windows = { { "1h", 3600, "the last hour" }, { "24h", 86400, "the last 24 hours" } },   -- example
  -- clipboard = { "pbpaste" },        -- prints the clipboard; e.g. { "wl-paste" } on Linux
  -- path = { "~/.local/share/mise/shims" },   -- example: more folders to find commands in
  -- rex = "/path/to/rex",             -- only if the rex command isn't found
}


-- pr-inbox (pr_inbox.lua) -----------------------------------------------------
--
-- A watcher, in its own "PR review inbox" session, that lists the PRs waiting
-- on your review and shows them as waiting on you in Rex. The picker starts
-- review sessions for the ones you tick, now or staged for later.
--
-- Needs: the reviews block above, and gh logged in.
-- Try:   rex do claude_pr_inbox dry_run=true   (this starts the watcher too)

require("pr_inbox").setup{
  key = "ctrl+space>w",                -- Claude: Pick PR Reviews…
  watch_key = "ctrl+space>shift+w",    -- Claude: Show PR Review Inbox
  -- hold_key = "ctrl+space>h",        -- Claude: Hold Posting… (with auto_review)

  -- The watcher's settings. The picker uses scope, bots and path too.
  args = {
    every = 300,                       -- seconds between checks
    -- scope = "me",                   -- "all" also counts requests to your teams
    -- bots = false,                   -- true lists PRs opened by bots too
    -- prepare = false,                -- true makes each new PR's worktree as it arrives
    -- cleanup = true,                 -- remove worktrees of approved, merged and closed PRs
    -- path = "~/.local/share/mise/shims",   -- example: more folders to find gh in
  },

  -- Optional: an unattended first-pass review of each new head commit of the
  -- PRs waiting on you, with the reviews block's auto_prompt. At most `max`
  -- run at once, and per_repo["owner/repo"] (or per_repo.default) per
  -- repository; the rest wait for the next check. Leave it out to start none.
  -- auto_review = { max = 3, per_repo = { default = 2, ["myorg/big-repo"] = 1 } },
}


-- support-inbox (support_inbox.lua) -------------------------------------------
--
-- A watcher, in its own "support inbox" session, that lists the open and
-- waiting tickets in a Front inbox. Tickets that are open and assigned to you
-- or to nobody show as waiting on you. The picker opens a Claude session for
-- the tickets you tick, with a prompt you pick.
--
-- Rex can't call MCP servers, so each check runs a headless Claude that may
-- only read Front. With Haiku a check costs about $0.01.
--
-- Needs: the launch block above, and Claude Code with a Front MCP connector
-- (ask Claude to call Front's get_my_identity to check).
-- Try:   rex do claude_support_inbox dry_run=true   (after the first check)

require("support_inbox").setup{
  key = "ctrl+space>s",                -- Claude: Pick Support Tickets…
  watch_key = "ctrl+space>shift+s",    -- Claude: Show Support Inbox

  inbox = "inb_xxxx",                  -- CHANGE: your inbox's ID; ask Claude to call Front's list_inboxes
  workspace = "support",               -- CHANGE: the launch workspace tickets open in

  -- The prompts the picker offers. {ticket}, {conversation}, {subject} and
  -- {status} are filled in from the ticket.
  prompts = {
    { title = "Look into it", prompt = "Look at Front ticket `{ticket}` and tell me what it's about." },
    { title = "Draft a reply", prompt = "Look at Front ticket `{ticket}` and help me draft a reply. Don't send it." },
  },

  -- The watcher's settings.
  args = {
    every = 900,                       -- seconds between checks
    -- on_call_every = 300,            -- example: check more often while on call
    -- working_every = 300,            -- ...and while you're working on a ticket
    -- on_call = true,                 -- read your on-call shifts from incident.io
    -- on_call_hours = "10-16",        -- example: or, on call these local hours...
    -- on_call_days = "mon-fri",       -- ...on these days
    front_host = "app.frontapp.com",   -- CHANGE: your Front workspace's host, e.g. acme.frontapp.com
    -- model = "haiku",                -- the model for the checks
    -- front_mcp = "claude_ai_Front_MCP",   -- the Front server's name in tool names (mcp__<name>__...)
    -- highlight = "urgent",           -- example: color statuses whose name contains this
    -- export_command = "export.sh",   -- example: a running export.sh with a ticket's ID in
                                       -- its command line marks that ticket "export running"
    -- path = "~/.local/share/mise/shims",   -- example: more folders to find claude in
  },
}


-- inbox (inbox.lua) -----------------------------------------------------------
--
-- The PR review inbox and the support inbox in one session, PRs on top and
-- tickets below, and one picker for both. Needs the pr_inbox and
-- support_inbox blocks above. Watchers already running in their own sessions
-- move into it. With it set up, the two inboxes' own pickers and "Show … Inbox"
-- actions start and show it, so their watch_key lines above can go.

require("inbox").setup{
  key = "ctrl+space>a",                -- Claude: Pick From Inbox…
  watch_key = "ctrl+space>shift+a",    -- Claude: Show Inbox
  -- ratio = 0.5,                      -- the PR board's share of the height
}


-- dashboard (dashboard.lua) ---------------------------------------------------
--
-- Every Rex session as a card, with what its Claudes and watchers are doing.
-- Click a card or press its number to go there.
--
-- Clicking a card needs Remote Control on in the Rex app (Settings > General
-- > Client Info). The number keys work without it.

require("dashboard").setup{
  key = "ctrl+space>d",                -- Claude: Dashboard
  number_keys = "ctrl+space",          -- ctrl+space, then 1..9: go to card 1..9 from any pane;
                                       -- a whole key, not just modifiers

  -- CHANGE to match your launch routes: what kind of work each launch session
  -- is, from its label. { Lua pattern, kind }; the first match wins. ticket,
  -- investigation, slack and linear have their own symbol, and any other kind
  -- is shown by name. PR reviews and the inbox watchers need no rule.
  kinds = {
    { "^TKT%-%d+$", "ticket" },
    { "^inv ", "investigation" },
    { "^slack ", "slack" },
    { "^ENG%-%d+$", "linear" },
  },
}


-- plan-pane (plan_pane.lua) ---------------------------------------------------
--
-- Beside the focused Claude: the plan it keeps, ticked off as it goes, and
-- what it's doing now. Press the key again, in either pane, to hide it. Tell
-- Claude to keep the plan file (see plan-pane/README.md), for example in your
-- CLAUDE.md.

require("plan_pane").setup{
  key = "ctrl+space>p",                -- Claude: Show or Hide Plan Pane
  -- width = 0.38,                     -- the pane's share of the width
}


-- worklog (worklog.lua) -------------------------------------------------------
--
-- A markdown file per day of what you did, filled in by a headless Claude that
-- sweeps your tools on a schedule. The prompt says what to collect: here a
-- skill of yours (see worklog/README.md). Its answer is checked against a
-- schema, and entries already in the day's file are skipped.

require("worklog").setup{
  watch_key = "ctrl+space>shift+l",    -- Claude: Show Work Log
  -- key = "ctrl+space>g",             -- Claude: Sweep Work Log Now
  dir = "~/Documents/worklog",         -- one file per day, YYYY-MM-DD.md
  prompt = "/worklog sweep {date}",    -- {date}, {start} and {end} (UTC) are filled in
  -- Section order in each day's file; the sweep picks from these.
  kinds = { "Pull requests", "Reviews", "Support", "Chat", "Issues", "Other" },
  -- The only tools the sweep may use: keep them read-only.
  tools = {
    "Bash(gh search prs:*)",
    "mcp__claude_ai_Slack__slack_search_public_and_private",
    "mcp__claude_ai_Linear__list_issues",
  },
  args = {
    every = 3600,                      -- seconds between sweeps of today
    hours = "8-18",                    -- local hours to sweep in
    -- weekends = true,                -- sweep on weekends too
    -- model = "sonnet",               -- the model for sweeps
    -- path = "~/.local/share/mise/shims",   -- example: more folders to find claude and your CLIs in
  },
}
