-- Rex action that opens a session with Claude Code reviewing a GitHub pull
-- request, in a git worktree at the PR's head.
--
--   claude_review   pick a PR (one on the clipboard, PRs waiting on your
--                   review, or any link you paste) and open its review session
--   claude_review_cleanup
--                   remove review worktrees, with those of merged, closed and
--                   approved-by-you PRs ticked first (closed=true removes them
--                   without asking)
--   claude_side     open a named helper Claude in its own tab of the current
--                   session, for example one with production data access that
--                   the reviewer can brief
--
-- Usage, in init.lua next to this file:
--
--   require("review").setup{
--     key = "ctrl+space>r",              -- optional key binding
--     project_roots = { "~/code" },      -- where to look for checkouts
--     model = "opus",                    -- optional; Claude's --model
--     flags = "--effort high",           -- optional; more flags for claude
--     prompt = "/my-review {url}",       -- Claude's first message; {url} is the PR link
--     scope = "me",                      -- the picker's PRs: "me" (requests to you by
--                                        -- name) or "all" (also to your teams)
--
--     -- Optional per-repository rules: "owner/repo" with * globs; the first
--     -- match wins.
--     prompts = { { "myorg/legacy", "Review {url}" } },     -- overrides prompt
--     setup = { { "myorg/api", "docker compose up -d db" } }, -- runs before Claude
--
--     -- Optional helper sessions for claude_side: a folder and the command
--     -- typed into a shell there.
--     side_sessions = {
--       data = { dir = "~/code/data-tools", command = "claude" },
--     },
--
--     -- Optional unattended reviews (`claude_review auto=true`, which the PR
--     -- inbox watcher uses): the first message, extra claude arguments (a
--     -- list, each one argument), and environment variables for Claude.
--     auto_prompt = "/my-review {url} unattended",
--     auto_flags = { "--allowedTools", "Bash(~/bin/post-review.sh:*)" },
--     auto_env = { POST_DRY_RUN = "1" },
--     -- { "owner/repo-glob", { VAR = value } } rules over auto_env; the first
--     -- matching rule's variables replace those of auto_env with the same name.
--     auto_env_rules = { { "acme/api", { POST_DRY_RUN = "0" } } },
--
--     -- Optional: a supervisor Claude that unattended reviews send their draft
--     -- to before posting (claude_review_supervisor opens it). Auto runs start
--     -- it when it isn't running, and get its name as REX_PR_SUPERVISOR.
--     supervisor = { prompt = "/my-supervisor", name = "pr-supervisor",
--                    dir = "~", model = nil, flags = {} },
--   }
--
-- Needs: gh (logged in), git, and a checkout of the PR's repository under
-- project_roots whose origin is that repository (a fork's checkout doesn't
-- count). The clipboard is read with `clipboard` (default pbpaste, on macOS);
-- if that command fails, that shortcut is skipped.
--
-- What it does:
--   1. Fetches the PR head into a worktree at <checkout>/.claude/worktrees/pr-N,
--      so the branch and edits you have in the checkout are never touched.
--      The folder is added to .git/info/exclude unless the repo ignores it.
--   2. Opens a session named "<repo>#N · <title>" with one shell, which runs
--      the repository's setup command (in the checkout, not the worktree:
--      tools such as docker compose name their project after the folder), then
--      starts Claude in the worktree with the prompt.
--   3. Running it again for the same PR goes back to that session.
--
-- Remove finished reviews' worktrees with claude_review_cleanup.

local M = {}

local SHELL = "com.superlogical.terminal.shell"
local HOME = os.getenv("HOME") or ""
-- Where review worktrees go, relative to the checkout.
local WORKTREES = ".claude/worktrees"

local opts = {
  key = nil,
  project_roots = {},
  project_depth = 4,
  command = "claude",
  model = nil,
  flags = nil,
  prompt = "Review the pull request {url}",
  -- Added after the prompt; {checkout} is the checkout's folder. false leaves it out.
  worktree_note = "(You're in a worktree of {checkout} at the PR head. That checkout"
    .. " has my own work in progress, so don't change it.)",
  scope = "me",
  clipboard = { "pbpaste" },
  prompts = {},
  setup = {},
  side_sessions = {},
  path = {},
  auto_prompt = nil,
  auto_flags = {},
  auto_env = {},
  auto_env_rules = {},
  supervisor = nil,
}

-- Where unattended reviews record what they posted, one JSON line each, and
-- where the PR inbox keeps a file for each PR you're posting yourself. Auto
-- runs get them as REX_PR_AUTO_LOG and REX_PR_HOLD_DIR. With a supervisor, auto
-- runs and the supervisor get REX_PR_SUPERVISE_DIR, where drafts wait for it.
local STATE_DIR = (os.getenv("XDG_STATE_HOME") or (HOME .. "/.local/state")) .. "/rex-workflows"
local AUTO_LOG = STATE_DIR .. "/pr-auto-reviews.jsonl"
local HOLD_DIR = STATE_DIR .. "/pr-holds"
local SUPERVISE_DIR = STATE_DIR .. "/pr-supervise"
-- The supervisor's tab label, which finds its session.
local SUPERVISOR_TAB = "pr supervisor"

-- Helpers --------------------------------------------------------------------

-- Rex runs actions with only the system folders on PATH, so gh, Homebrew tools
-- and ~/.local/bin aren't found. Every command here gets this PATH instead;
-- setup's `path` adds folders in front.
local function search_path()
  local dirs = {}
  for _, d in ipairs(opts.path) do dirs[#dirs + 1] = (d:gsub("^~/", HOME .. "/")) end
  for _, d in ipairs{ "/opt/homebrew/bin", "/usr/local/bin", HOME .. "/.local/bin",
      HOME .. "/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin" } do
    dirs[#dirs + 1] = d
  end
  return table.concat(dirs, ":")
end

local exec = rex.exec
local function run(argv, o)
  o = o or {}
  o.env = o.env or {}
  if o.env.PATH == nil then o.env.PATH = search_path() end
  return exec(argv, o)
end

local function expand(path)
  if path == "~" then return HOME end
  return (path:gsub("^~/", HOME .. "/"))
end

local function shorten(path)
  if path:sub(1, #HOME + 1) == HOME .. "/" then return "~" .. path:sub(#HOME + 1) end
  return path
end

local function basename(path)
  return path:match("([^/]+)/?$") or path
end

local function is_dir(path)
  local r = run{ "test", "-d", path }
  return r ~= nil and r.ok
end

local function shell_quote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function b64(s)
  return ((s:gsub(".", function(c)
    local b, bits = c:byte(), ""
    for i = 8, 1, -1 do bits = bits .. (b % 2 ^ i - b % 2 ^ (i - 1) > 0 and "1" or "0") end
    return bits
  end) .. "0000"):gsub("%d%d%d?%d?%d?%d?", function(x)
    if #x < 6 then return "" end
    local n = 0
    for i = 1, 6 do n = n + (x:sub(i, i) == "1" and 2 ^ (6 - i) or 0) end
    return B64:sub(n + 1, n + 1)
  end) .. ({ "", "==", "=" })[#s % 3 + 1])
end

local function glob_match(glob, s)
  local pattern = "^" .. glob:lower():gsub("[%^%$%(%)%%%.%[%]%+%-%?]", "%%%0"):gsub("%*", ".*") .. "$"
  return s:lower():match(pattern) ~= nil
end

-- The command of the first rule whose glob matches name, or nil.
local function rule_for(rules, name)
  for _, rule in ipairs(rules) do
    if glob_match(rule[1], name) then return rule[2] end
  end
end

-- Show a session in the app whose key or palette ran the action. From
-- `rex do` the app only accepts actions with Remote Control on, so don't ask.
local function show_session(ctx, session_id)
  if ctx.origin ~= "key" and ctx.origin ~= "palette" then return end
  pcall(rex.client.queue, "session.select", { session_id = session_id })
end

-- The session with a tab labelled label. The session's own label can't be
-- used: a Claude that's told to name its Rex session renames it. Also lets this
-- connection reach every session.
local function session_with_tab(label)
  local list = rex.call("session.attach_all", { event_scope = "session" })
  for _, s in ipairs((list and list.sessions) or {}) do
    local view = rex.session.view{ session_id = s.session_id }
    for _, w in ipairs((view and view.windows) or {}) do
      -- Any case: a repo's name in a link may differ in case from its remote.
      if w.label and w.label:lower() == label:lower() then return s.session_id end
    end
  end
end

-- The session holding a review, found by its tab label ("review <repo>#N").
local function review_session(key)
  return session_with_tab("review " .. key)
end

-- Pull requests ----------------------------------------------------------------

-- "https://github.com/o/r/pull/12" or "o/r#12" -> { owner, repo, number, url }
local function parse_pr(text)
  if text == nil then return nil end
  text = trim(text)
  local owner, repo, n = text:match("github%.com/([%w._-]+)/([%w._-]+)/pull/(%d+)")
  if owner == nil then owner, repo, n = text:match("^([%w._-]+)/([%w._-]+)#(%d+)$") end
  if owner == nil then return nil end
  return { owner = owner, repo = repo, number = tonumber(n),
           url = "https://github.com/" .. owner .. "/" .. repo .. "/pull/" .. n }
end

-- Ask which PR to review: one on the clipboard first, then PRs waiting on your
-- review, or paste any link.
local function pick_pr()
  local items, seen = {}, {}
  local clip = run(opts.clipboard)
  local copied = parse_pr(clip and clip.ok and clip.stdout)
  if copied then
    seen[copied.url] = true
    items[#items + 1] = { id = copied.url, title = copied.repo .. "#" .. copied.number,
      subtitle = "from the clipboard", icon = "link" }
  end
  -- gh has no flag for requests to you alone; the search qualifier does it.
  local who = opts.scope == "all" and { "--review-requested=@me" } or { "--", "user-review-requested:@me" }
  local argv = { "gh", "search", "prs", "--state=open",
    "--json", "number,title,repository,author,url", "--limit", "30" }
  for _, a in ipairs(who) do argv[#argv + 1] = a end
  local r = run(argv, { timeout = 15 })
  local requested = (r and r.ok and rex.json.decode(r.stdout)) or {}
  for _, p in ipairs(requested) do
    if not seen[p.url] then
      items[#items + 1] = { id = p.url, title = p.title, icon = "branch",
        subtitle = p.repository.nameWithOwner .. "#" .. p.number .. " · " .. p.author.login,
        detail = "review requested" }
    end
  end
  local choice = rex.ui.pick{
    title = "Review PR",
    placeholder = "Filter, or paste a PR link",
    items = items,
    allow_other = true,
  }
  if choice == nil then return nil end
  local pr = parse_pr(type(choice) == "table" and choice.text or choice)
  if pr == nil then error("not a GitHub pull request link", 0) end
  return pr
end

-- Checkouts ----------------------------------------------------------------

-- Git checkouts under project_roots, leaving out review worktrees.
local function git_checkouts()
  local out = {}
  for _, root in ipairs(opts.project_roots) do
    local r = run({ "find", expand(root), "-maxdepth", tostring(opts.project_depth),
      "-name", ".git", "-prune" }, { timeout = 5 })
    for line in ((r and r.stdout) or ""):gmatch("[^\n]+") do
      local dir = line:gsub("/%.git$", "")
      if not dir:find("/" .. WORKTREES .. "/", 1, true) then out[#out + 1] = dir end
    end
  end
  return out
end

-- "owner/repo" for a GitHub remote of a checkout, in lower case.
local function github_repo(dir, remote)
  local r = run{ "git", "-C", dir, "remote", "get-url", remote }
  if not (r and r.ok) then return nil end
  local url = trim(r.stdout):lower():gsub("%.git$", "")
  return url:match("github%.com[:/](.+)$")
end

-- Checkouts whose origin is the PR's repository.
local function checkouts_of(pr)
  local want = (pr.owner .. "/" .. pr.repo):lower()
  local all = git_checkouts()
  local found = {}
  -- Most checkouts are named after their repository, so look at those first.
  for _, named in ipairs{ true, false } do
    for _, dir in ipairs(all) do
      if (basename(dir):lower() == pr.repo:lower()) == named
          and github_repo(dir, "origin") == want then
        found[#found + 1] = dir
      end
    end
    if #found > 0 then break end
  end
  return found
end

-- "owner/repo" (lower case) -> the checkouts whose origin is it, for every
-- checkout under project_roots. Forks, whose origin is your own copy, count
-- under that copy.
local function checkout_map()
  local map = {}
  for _, dir in ipairs(git_checkouts()) do
    local repo = github_repo(dir, "origin")
    if repo then
      map[repo] = map[repo] or {}
      table.insert(map[repo], dir)
    end
  end
  return map
end

-- Where to clone a repository: the first project root, then the owner's name in
-- lower case, then the repository's.
local function clone_hint(pr)
  local root = opts.project_roots[1] or "~"
  return "gh repo clone " .. pr.owner .. "/" .. pr.repo .. " " .. root .. "/" .. pr.owner:lower() .. "/" .. pr.repo
end

-- Where a checkout keeps a PR's fetched head. Outside refs/heads, so it isn't
-- listed as a branch; claude_review_cleanup deletes it with the worktree.
local function review_ref(number) return "refs/rex-review/pr-" .. number end

-- A worktree of the checkout at the PR's head, in WORKTREES/pr-N.
local function review_worktree(checkout, pr)
  local function git(...)
    local r, err = run({ "git", "-C", checkout, ... }, { timeout = 25 })
    if r == nil then error(err, 0) end
    return r
  end
  local rel = WORKTREES .. "/pr-" .. pr.number
  local wt = checkout .. "/" .. rel

  -- Keep the worktree out of the checkout's git status, locally only.
  if not git("check-ignore", "-q", rel).ok then
    local common = trim(git("rev-parse", "--path-format=absolute", "--git-common-dir").stdout)
    local f = io.open(common .. "/info/exclude", "a")
    if f then f:write("/" .. WORKTREES .. "/\n"); f:close() end
  end

  -- A ref for each PR, not FETCH_HEAD: another review starting in this checkout
  -- at the same time would replace that before it's read here.
  local ref = review_ref(pr.number)
  -- --no-prune: with fetch.prune set, git can take a ref from an earlier fetch as
  -- gone from the remote, and delete it.
  local fetch = git("fetch", "-q", "--no-prune", "origin", "+refs/pull/" .. pr.number .. "/head:" .. ref)
  if not fetch.ok then error("git fetch failed: " .. fetch.stderr, 0) end
  local parsed = git("rev-parse", "--verify", ref)
  if not parsed.ok then error("can't read the PR's head: " .. parsed.stderr, 0) end
  local head = trim(parsed.stdout)

  if is_dir(wt) then
    -- A review from before: move it to the new head unless tracked files have
    -- changes. Untracked files (probe tests, build copies) don't hold it back.
    local status = run{ "git", "-C", wt, "status", "--porcelain", "--untracked-files=no" }
    if status and status.ok and status.stdout == "" then
      local co = run{ "git", "-C", wt, "checkout", "-q", "--detach", head }
      if not (co and co.ok) then
        error("couldn't move " .. wt .. " to the PR's new head: " .. trim((co and co.stderr) or ""), 0)
      end
    end
  else
    local add = git("worktree", "add", "-q", "--detach", wt, head)
    if not add.ok then error("git worktree add failed: " .. add.stderr, 0) end
  end
  return wt
end

-- The line typed into the review's shell. auto: an unattended review, with
-- auto_prompt, auto_flags and auto_env.
local function review_line(pr, checkout, auto)
  local name = pr.owner .. "/" .. pr.repo
  local template = rule_for(opts.prompts, name) or opts.prompt
  if auto then template = opts.auto_prompt end
  local prompt = template:gsub("{url}", function() return pr.url end)
  if opts.worktree_note then
    prompt = prompt .. " " .. opts.worktree_note:gsub("{checkout}", function() return shorten(checkout) end)
  end

  local line = opts.command
  if auto then
    local env = { REX_PR_AUTO_LOG = AUTO_LOG, REX_PR_HOLD_DIR = HOLD_DIR }
    if opts.supervisor then
      env.REX_PR_SUPERVISOR = opts.supervisor.name or "pr-supervisor"
      env.REX_PR_SUPERVISE_DIR = SUPERVISE_DIR
    end
    for k, v in pairs(opts.auto_env) do env[k] = v end
    for k, v in pairs(rule_for(opts.auto_env_rules, name) or {}) do env[k] = v end
    local names = {}
    for k in pairs(env) do names[#names + 1] = k end
    table.sort(names)
    local vars = {}
    for _, k in ipairs(names) do vars[#vars + 1] = k .. "=" .. shell_quote(tostring(env[k])) end
    line = table.concat(vars, " ") .. " " .. line
  end
  if opts.model then line = line .. " --model " .. shell_quote(opts.model) end
  for f in (opts.flags or ""):gmatch("%S+") do line = line .. " " .. shell_quote(f) end
  if auto then
    for _, f in ipairs(opts.auto_flags) do line = line .. " " .. shell_quote(f) end
    -- Options such as --allowedTools take several values and would swallow
    -- the prompt; "--" ends them.
    line = line .. " --"
  end
  line = line .. " " .. shell_quote(prompt)

  local setup = rule_for(opts.setup, name)
  if setup then
    -- Claude starts even if the setup fails; its output stays in the pane.
    line = "(cd " .. shell_quote(checkout) .. " && " .. setup .. "); " .. line
  end
  return line
end

-- Supervisor -----------------------------------------------------------------

-- Whether a Claude session named name is running. Claude Code keeps a file for
-- each running session, <config>/sessions/<pid>.json, that holds its name.
local function claude_running(name)
  local dir = (os.getenv("CLAUDE_CONFIG_DIR") or (HOME .. "/.claude")) .. "/sessions"
  local r = run{ "ls", dir }
  if r == nil or not r.ok then return false end
  for file in r.stdout:gmatch("[^\n]+") do
    if file:match("^%d+%.json$") then
      local f = io.open(dir .. "/" .. file)
      local text = f and f:read("*a")
      if f then f:close() end
      local ok, s = pcall(rex.json.decode, text or "")
      if ok and type(s) == "table" and s.name == name and s.pid then
        local alive = run{ "kill", "-0", tostring(s.pid) }
        if alive and alive.ok then return true end
      end
    end
  end
  return false
end

-- Start the supervisor unless it's running, and return its session (nil when
-- it was already running outside Rex). A tab that's there without a running
-- Claude is left alone: its Claude may still be starting.
local function ensure_supervisor()
  local sup = opts.supervisor
  local name = sup.name or "pr-supervisor"
  local sid = session_with_tab(SUPERVISOR_TAB)
  if sid or claude_running(name) then return sid end

  local line = "REX_PR_SUPERVISE_DIR=" .. shell_quote(SUPERVISE_DIR) .. " " .. opts.command
    .. " -n " .. shell_quote(name)
  local model = sup.model or opts.model
  if model then line = line .. " --model " .. shell_quote(model) end
  for _, f in ipairs(sup.flags or {}) do line = line .. " " .. shell_quote(f) end
  line = line .. " -- " .. shell_quote(sup.prompt)

  run{ "mkdir", "-p", SUPERVISE_DIR }
  local s, err = rex.call("session.create", {
    label = "PR review supervisor",
    initial_windows = { {
      window_label = SUPERVISOR_TAB,
      layout = { block = { flavor = SHELL, label = name,
        options = { cwd = expand(sup.dir or "~"), initial_input = line .. "\r" } } },
    } },
  })
  if s == nil then error("can't start the review supervisor: " .. tostring(err), 0) end
  return s.session_id
end

rex.action{
  name = "claude_review_supervisor",
  title = "Claude: Show Review Supervisor",
  description = "Switch to the Claude that checks unattended reviews before they post, starting it if needed.",
  category = "Claude",
  run = function(ctx)
    if not opts.supervisor then error("supervisor isn't set in review.setup", 0) end
    local sid = ensure_supervisor()
    if sid then show_session(ctx, sid) end
    return { session_id = sid, name = opts.supervisor.name or "pr-supervisor" }
  end,
}

-- Action ---------------------------------------------------------------------

rex.action{
  name = "claude_review",
  title = "Claude: Review PR…",
  description = "Open a session with Claude reviewing a pull request, in a worktree at its head.",
  category = "Claude",
  args = {
    pr = "string?",         -- a PR link or owner/repo#N; skips the picker
    dry_run = "boolean?",   -- only say what it would do
    prepare = "boolean?",   -- only create or update the worktree; no session
    stage = "boolean?",     -- open the session with the review command typed
                            -- but not run; press Return in it to start
    auto = "boolean?",      -- an unattended review, with auto_prompt, auto_flags
                            -- and auto_env; never asks anything
  },
  run = function(ctx, args)
    if args.auto and not opts.auto_prompt then
      error("auto=true needs auto_prompt in review.setup", 0)
    end
    local pr
    if args.pr then
      pr = parse_pr(args.pr)
      if pr == nil then error(args.pr .. ": not a GitHub pull request link", 0) end
    else
      pr = pick_pr()
      if pr == nil then return end
    end
    local key = pr.repo .. "#" .. pr.number

    -- Already reviewing it: go back to that session.
    local existing = review_session(key)
    if existing then
      show_session(ctx, existing)
      return { session_id = existing, existing = true }
    end

    local checkouts = checkouts_of(pr)
    if #checkouts == 0 then
      error("no checkout of " .. pr.owner .. "/" .. pr.repo .. " under "
        .. table.concat(opts.project_roots, ", ") .. " with that origin. Clone it: " .. clone_hint(pr), 0)
    end
    local checkout = checkouts[1]
    if #checkouts > 1 and args.auto then
      error("several checkouts of " .. pr.owner .. "/" .. pr.repo .. " are named " .. pr.repo
        .. "; start this review yourself to pick one", 0)
    elseif #checkouts > 1 then
      local items = {}
      for _, d in ipairs(checkouts) do items[#items + 1] = { id = d, title = shorten(d), icon = "folder" } end
      checkout = rex.ui.pick{ title = "Which checkout?", items = items }
      if checkout == nil then return end
    end

    local line = review_line(pr, checkout, args.auto)
    if args.dry_run then
      return { pr = pr.url, checkout = checkout, command = line }
    end

    local wt = review_worktree(checkout, pr)
    if args.prepare then return { pr = pr.url, worktree = wt, prepared = true } end
    if args.auto and opts.supervisor then ensure_supervisor() end

    -- Run the review now, or (stage) leave its command at the prompt. A staged
    -- session reports "done" (program status), which Rex keeps after the
    -- shell's prompt appears, so the session shows as ready for you.
    local input = line .. "\r"
    if args.stage then
      input = "printf '\\033]7501;state=done:app=reviews:msg=%s\\007' "
        .. shell_quote(b64("Review staged: press Return to start")) .. "; clear\r" .. line
    end
    local t = run({ "gh", "pr", "view", pr.url, "--json", "title", "-q", ".title" }, { timeout = 10 })
    local title = (t and t.ok) and trim(t.stdout) or ""

    local s, err = rex.call("session.create", {
      label = (key .. " · " .. title):sub(1, 128),
      initial_windows = { {
        window_label = ("review " .. key):sub(1, 128),
        layout = { block = { flavor = SHELL, label = key,
          options = { cwd = wt, initial_input = input } } },
      } },
    })
    if s == nil then error(err, 0) end
    show_session(ctx, s.session_id)
    return { session_id = s.session_id, worktree = wt }
  end,
}

rex.action{
  name = "claude_review_checkouts",
  title = "Claude: List Review Checkouts",
  description = "Which repositories have a checkout under project_roots, by their origin.",
  category = "Claude",
  run = function() return checkout_map() end,
}

-- Cleanup --------------------------------------------------------------------

-- Review worktrees (WORKTREES/pr-N) in checkouts under project_roots,
-- with the PR's state from gh.
local function review_worktrees()
  -- The checkouts that have a WORKTREES folder, found with one shell instead
  -- of a test per checkout.
  local argv = { "sh", "-c", 'for d; do [ -d "$d/' .. WORKTREES .. '" ] && echo "$d"; done', "sh" }
  for _, dir in ipairs(git_checkouts()) do argv[#argv + 1] = dir end
  local r = run(argv, { timeout = 10 })

  -- Your GitHub login, to find your own approval on each PR.
  local who = run({ "gh", "api", "user", "-q", ".login" }, { timeout = 10 })
  local me = (who and who.ok) and trim(who.stdout) or nil

  local out = {}
  for checkout in ((r and r.stdout) or ""):gmatch("[^\n]+") do
    local repo = github_repo(checkout, "origin")
    local wl = run{ "git", "-C", checkout, "worktree", "list", "--porcelain" }
    for wt in ((wl and wl.stdout) or ""):gmatch("worktree ([^\n]+)") do
      local n = wt:match("/" .. WORKTREES:gsub("%p", "%%%0") .. "/pr%-(%d+)$")
      if n and repo then
        local name = basename(repo)
        local st = run({ "gh", "pr", "view", n, "--repo", repo, "--json", "state,latestReviews" },
          { timeout = 10 })
        local pr = (st and st.ok) and rex.json.decode(st.stdout) or {}
        local approved = false
        for _, rv in ipairs(pr.latestReviews or {}) do
          if me and rv.author and rv.author.login == me and rv.state == "APPROVED" then approved = true end
        end
        -- Changes to tracked files only: untracked ones are the review's probe
        -- tests and build copies, which removal (--force) clears.
        local status = run{ "git", "-C", wt, "status", "--porcelain", "--untracked-files=no" }
        local open_session = review_session(name .. "#" .. n) ~= nil
        out[#out + 1] = {
          path = wt, checkout = checkout, repo = repo, number = tonumber(n),
          state = pr.state or "UNKNOWN", approved = approved,
          changed = status ~= nil and status.ok and status.stdout ~= "",
          session_open = open_session,
        }
      end
    end
  end
  return out
end

rex.action{
  name = "claude_review_cleanup",
  title = "Claude: Clean Up Review Worktrees…",
  description = "Remove review worktrees, with those of merged, closed and approved PRs ticked first.",
  category = "Claude",
  args = {
    dry_run = "boolean?",   -- only list them
    closed = "boolean?",    -- skip the picker: remove those of merged and closed PRs,
                            -- and of PRs you've approved,
                            -- that have no changes and no open session
  },
  run = function(ctx, args)
    local found = review_worktrees()
    if args.dry_run then return found end
    if #found == 0 then return { removed = {} } end

    local items, by_path, done = {}, {}, {}
    for _, w in ipairs(found) do
      by_path[w.path] = w
      local notes = { w.state:lower() }
      if w.approved then notes[#notes + 1] = "approved by you" end
      if w.changed then notes[#notes + 1] = "has changes" end
      if w.session_open then notes[#notes + 1] = "session open" end
      local finished = (w.state == "MERGED" or w.state == "CLOSED" or w.approved) and not w.session_open
      if finished and not w.changed then done[#done + 1] = w.path end
      items[#items + 1] = {
        id = w.path,
        title = basename(w.repo) .. "#" .. w.number,
        subtitle = shorten(w.path),
        detail = table.concat(notes, ", "),
        icon = "branch",
        selected = finished or nil,
      }
    end
    local chosen = done
    if not args.closed then
      chosen = rex.ui.pick{
        title = "Remove review worktrees",
        placeholder = "Filter",
        items = items,
        multiple = true,
        confirm = "Remove",
      }
      if chosen == nil then return end
    end

    local removed, failed = {}, {}
    for _, path in ipairs(chosen) do
      local w = by_path[path]
      -- --force: probe tests and build copies are untracked files, and the
      -- picker showed which worktrees have changes.
      local r = run({ "git", "-C", w.checkout, "worktree", "remove", "--force", w.path },
        { timeout = 25 })
      if r and r.ok then
        removed[#removed + 1] = shorten(w.path)
        run{ "git", "-C", w.checkout, "worktree", "prune" }
        run{ "git", "-C", w.checkout, "update-ref", "-d", review_ref(w.number) }
      else
        failed[#failed + 1] = { path = shorten(w.path), error = r and trim(r.stderr) or "git didn't run" }
      end
    end
    return { removed = removed, failed = failed }
  end,
}

-- Side sessions ----------------------------------------------------------------

-- A named helper session in its own tab of the caller's Rex session, such as a
-- Claude with access to production data that a reviewer briefs over
-- SendMessage. A Claude running in a Rex terminal opens one with
--   rex do claude_side name=<name>
-- which uses that terminal's session. Opening the same name again returns the
-- tab that's already there.
rex.action{
  name = "claude_side",
  title = "Claude: Open Side Session…",
  description = "Open a helper Claude from side_sessions in its own tab of this session.",
  category = "Claude",
  args = {
    name = "string?",       -- a key of side_sessions; asks when left out
    focus = "boolean?",     -- switch to the new tab (default: stay where you are)
  },
  run = function(ctx, args)
    local name = args.name
    if name == nil then
      local items = {}
      for n, side in pairs(opts.side_sessions) do
        items[#items + 1] = { id = n, title = n, subtitle = side.dir, icon = "terminal" }
      end
      table.sort(items, function(a, b) return a.id < b.id end)
      name = rex.ui.pick{ title = "Side session", items = items }
      if name == nil then return end
    end
    local side = opts.side_sessions[name]
    if side == nil then error("no side session named " .. name .. " in side_sessions", 0) end
    local dir = expand(side.dir)
    if not is_dir(dir) then error(side.dir .. ": not a folder", 0) end

    -- Already open in this session: return that tab.
    local view = rex.session.view{}
    for _, w in ipairs((view and view.windows) or {}) do
      if w.label == name then
        return { session_id = ctx.session_id, window_id = w.window_id,
                 block_id = w.focused_block_id, existing = true }
      end
    end

    local w, err = rex.session.new_window{
      window_label = name,
      focus = args.focus == true,
      layout = { block = { flavor = SHELL, label = name,
        options = { cwd = dir, initial_input = side.command .. "\r" } } },
    }
    if w == nil then error(err, 0) end
    return { session_id = ctx.session_id, window_id = w.window_id,
             block_id = w.block_ids[1], dir = dir }
  end,
}

-- Setup ----------------------------------------------------------------------

local KNOWN = {
  key = true, project_roots = true, project_depth = true, command = true,
  model = true, flags = true, prompt = true, prompts = true, setup = true,
  side_sessions = true, path = true, worktree_note = true, scope = true, clipboard = true,
  auto_prompt = true, auto_flags = true, auto_env = true, auto_env_rules = true, supervisor = true,
}

function M.setup(user)
  for k, v in pairs(user or {}) do
    if not KNOWN[k] then error("review.setup: unknown option " .. k, 2) end
    opts[k] = v
  end
  if type(opts.auto_flags) ~= "table" then error("review.setup: auto_flags is a list of arguments", 2) end
  if type(opts.auto_env) ~= "table" then error("review.setup: auto_env is a table of variables", 2) end
  local function check_names(env)
    for k in pairs(env) do
      if type(k) ~= "string" or not k:match("^[%a_][%w_]*$") then
        error("review.setup: " .. tostring(k) .. " isn't a variable name (letters, digits and _)", 3)
      end
    end
  end
  check_names(opts.auto_env)
  for _, rule in ipairs(opts.auto_env_rules) do
    if type(rule) ~= "table" or type(rule[1]) ~= "string" or type(rule[2]) ~= "table" then
      error("review.setup: auto_env_rules are { \"owner/repo-glob\", { VAR = value } } rules", 2)
    end
    check_names(rule[2])
  end
  local sup = opts.supervisor
  if sup ~= nil and sup ~= false then
    if type(sup) ~= "table" or type(sup.prompt) ~= "string" then
      error("review.setup: supervisor is a table with at least a prompt", 2)
    end
    for k in pairs(sup) do
      if not ({ prompt = true, name = true, dir = true, model = true, flags = true })[k] then
        error("review.setup: unknown supervisor option " .. k, 2)
      end
    end
    if sup.flags ~= nil and type(sup.flags) ~= "table" then
      error("review.setup: supervisor.flags is a list of arguments", 2)
    end
  else
    opts.supervisor = nil
  end
  if opts.key then rex.bind(opts.key, "claude_review") end
  return M
end

return M
