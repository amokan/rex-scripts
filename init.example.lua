-- An example ~/.config/rex/init.lua with every workflow in this repository.
--
-- Copy the blocks for the workflows you use, and put each workflow's module
-- (review.lua, launch.lua, ...) in the same folder. Then run: rex config reload
--
-- The blocks are in an order that works: pr_inbox uses the reviews workflow,
-- and support_inbox uses a launch workspace. The names, folders, ticket IDs and
-- commands are examples: change them to yours.
--
-- Every key here is a sequence: press ctrl+space, let go, then the second key
-- (ctrl+space>r is ctrl+space, then r). No two are the same. With these
-- bindings ctrl+space alone no longer reaches the terminal; if you need it,
-- pick another first key, or single keys such as "alt+cmd+r", but check them
-- against macOS's own shortcuts (alt+cmd+d shows and hides the Dock).

-- reviews: review a GitHub PR in its own session and worktree -----------------

require("review").setup{
  key = "ctrl+space>r",

  -- Folders that hold your checkouts; searched 4 levels deep.
  project_roots = { "~/code" },

  model = "opus",

  -- Claude's first message. {url} is the PR link. Use your own review skill
  -- here, e.g. "/my-review {url}"; the default is "Review the pull request {url}".
  prompt = "Review the pull request {url}",

  -- Optional: added after the prompt, so Claude leaves your checkout alone.
  -- {checkout} is its folder; false leaves the note out.
  -- worktree_note = "(You're in a worktree of {checkout} at the PR head. Don't change that checkout.)",

  -- Optional: a command run in a repository's checkout before Claude starts.
  -- Rules match "owner/repo" with * globs; the first match wins.
  setup = {
    { "myorg/api", "docker compose up -d db" },
  },

  -- Optional: helper Claudes the reviewer (or you) can open in a tab of the
  -- review's session with `rex do claude_side name=<name>`.
  side_sessions = {
    data = { dir = "~/code/data-tools", command = "claude" },
  },
}

-- launch: open a Claude session for the link or ticket on the clipboard -------

require("launch").setup{
  open_key = "ctrl+space>o",
  investigate_key = "ctrl+space>i",
  timezones = { { "UTC", 0 } },

  workspaces = {
    support = { dir = "~/code/support-tools", command = "mise run claude" },
    data = { dir = "~/code/data-tools", command = "claude --model opus" },
    notes = { dir = "~/notes", command = "claude --model opus" },
    api = { dir = "~/code/api", command = "claude --model opus" },
  },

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
  },
}

-- pr-inbox: the PRs waiting on your review (needs reviews) --------------------

require("pr_inbox").setup{
  key = "ctrl+space>w",                -- Claude: Pick PR Reviews…
  watch_key = "ctrl+space>shift+w",    -- Claude: Show PR Review Inbox
  args = { every = 300 },              -- the watcher's arguments; see pr-inbox/README.md
}

-- support-inbox: open and waiting Front tickets (needs a launch workspace) -----

require("support_inbox").setup{
  key = "ctrl+space>s",                -- Claude: Pick Support Tickets…
  watch_key = "ctrl+space>shift+s",    -- Claude: Show Support Inbox
  inbox = "inb_xxxx",                  -- your Front inbox's ID
  workspace = "support",               -- a launch workspace
  args = { every = 900, front_host = "app.frontapp.com" },  -- or your workspace's, like acme.frontapp.com
  prompts = {
    { title = "Look into it", prompt = "Look at Front ticket `{ticket}` and tell me what it's about." },
    { title = "Draft a reply", prompt = "Look at Front ticket `{ticket}` and help me draft a reply. Don't send it." },
  },
}

-- dashboard: every Rex session as a card --------------------------------------

require("dashboard").setup{
  key = "ctrl+space>d",                -- Claude: Dashboard
  number_keys = "ctrl+space",          -- ctrl+space, then 1..9: go to card 1..9, from any pane

  -- The kind of work each launch session is, from the label its route or
  -- investigation gave it; matches the launch block above. { pattern, kind }.
  kinds = {
    { "^TKT%-%d+$", "ticket" },
    { "^inv ", "investigation" },
    { "^slack ", "slack" },
    { "^ENG%-%d+$", "linear" },
  },
}
