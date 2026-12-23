-- A PR review inbox for Rex: the pull requests waiting on your review. Run it
-- in a terminal you leave open:
--
--   rex do ./pr_inbox.lua every=300 prepare=true
--
-- or load it from init.lua, which also gives you a picker for starting reviews:
--
--   require("pr_inbox").setup{
--     key = "ctrl+space>w",                     -- Claude: Pick PR Reviews…
--     watch_key = "ctrl+space>shift+w",         -- Claude: Show PR Review Inbox
--     args = { every = 300, prepare = true },   -- the arguments below
--   }
--
-- "Claude: Pick PR Reviews…" (claude_pr_inbox) starts the watcher in a "PR
-- review inbox" session if it isn't running, then lists the PRs waiting on
-- you. Tick the ones you want, then either start their reviews now or stage
-- them: each gets its review session with the command typed at the prompt,
-- ready for you to press Return. Needs the reviews workflow (review.lua) too.
-- "Claude: Show PR Review Inbox" (claude_pr_inbox_watch) switches to the
-- watcher.
--
-- Every `every` seconds (default 300) it asks GitHub which open PRs request
-- your review (scope=me, the default: requests to you by name; scope=all
-- also counts requests to your teams, which can be many times more), and
-- which are assigned to you by someone else and not yet reviewed by you. PRs
-- opened by bots are left out unless bots=true. It reports each one as a
-- "blocked" program status record in this terminal (app "pr-reviews", titled
-- "repo#N", with the PR title and author), so Rex lists it with the other
-- things waiting on you. When a PR leaves that list (you reviewed it, or it
-- merged or closed) its record is cleared.
--
-- With the reviews workflow (review.lua) loaded in Rex:
--   prepare=true   creates each new PR's review worktree as it arrives, with
--                  `claude_review prepare=true`, so opening the review is quick.
--                  PRs with no checkout under its project_roots are skipped.
--   cleanup=true   (default) runs `claude_review_cleanup closed=true` on every
--                  check, removing the worktrees of PRs that merged, closed, or
--                  that you've approved, once their review session is closed
--                  and they have no changes.
--
-- Needs gh, logged in. If it isn't in Homebrew's folders, /usr/local/bin,
-- ~/.local/bin or ~/bin, give its folder as path=<dir>[:<dir>...] (in init.lua,
-- args.path, a string or a list). Stop it with Ctrl-C; its records go away with it.

-- Shared --------------------------------------------------------------------

local HOME = os.getenv("HOME") or ""

-- Rex runs actions with only the system folders on PATH, so gh isn't found
-- there. Commands get a fuller one, with the `path` argument's folders first.
local DEFAULT_PATH = { "/opt/homebrew/bin", "/usr/local/bin", HOME .. "/.local/bin",
  HOME .. "/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
  -- The rex command inside the Rex app, when it isn't in any of those.
  HOME .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS" }
local PATH = table.concat(DEFAULT_PATH, ":")

-- `path` as one ":"-separated string, from a string or a list of folders.
local function path_arg(extra)
  if type(extra) == "table" then return table.concat(extra, ":") end
  return extra
end

local function set_path(extra)
  local dirs = {}
  for d in (path_arg(extra) or ""):gmatch("[^:]+") do dirs[#dirs + 1] = (d:gsub("^~/", HOME .. "/")) end
  for _, d in ipairs(DEFAULT_PATH) do dirs[#dirs + 1] = d end
  PATH = table.concat(dirs, ":")
end

local function run(argv, o)
  o = o or {}
  o.env = { PATH = PATH }
  return rex.exec(argv, o)
end

-- Open PRs waiting on your review: those that request your review, and those
-- assigned to you that someone else opened and you haven't reviewed yet (some
-- teams ask for a review by assigning the PR rather than requesting one).
-- scope "me": requests to you by name; "all": also requests to your teams.
-- PRs opened by bots are left out unless bots is true. Returns a list of
-- { repo, owner_repo, number, title, author, url }, or nil and an error message.
local function review_requests(scope, bots)
  local base = { "gh", "search", "prs", "--state=open", "--limit", "100",
    "--json", "number,title,repository,author,url,createdAt" }
  local searches = {
    -- gh has no flag for requests to you alone; the search qualifier does it.
    scope == "all" and { "--review-requested=@me" } or { "--", "user-review-requested:@me" },
    { "--", "assignee:@me", "-author:@me", "-reviewed-by:@me" },
  }
  local out, seen = {}, {}
  for _, extra in ipairs(searches) do
    local argv = {}
    for _, a in ipairs(base) do argv[#argv + 1] = a end
    for _, a in ipairs(extra) do argv[#argv + 1] = a end
    local r = run(argv, { timeout = 30 })
    if not (r and r.ok) then
      return nil, ((r and r.stderr) or "gh didn't run"):gsub("%s+$", "")
    end
    for _, p in ipairs(rex.json.decode(r.stdout) or {}) do
      local login = p.author.login
      local is_bot = login:find("%[bot%]$") or login:find("^dependabot") or login:find("^app/")
      if (bots or not is_bot) and not seen[p.url] then
        seen[p.url] = true
        out[#out + 1] = { repo = p.repository.name, owner_repo = p.repository.nameWithOwner,
          number = p.number, title = p.title, author = login, url = p.url, created_at = p.createdAt }
      end
    end
  end
  -- Newest first across both searches. The timestamps are ISO 8601 in UTC,
  -- so they sort as strings.
  table.sort(out, function(a, b) return (a.created_at or "") > (b.created_at or "") end)
  return out
end

-- Loaded from init.lua --------------------------------------------------------

-- In init.lua there are no script arguments: define the actions and stop here.
if rex.args == nil then
  local M = {}
  local SCRIPT = debug.getinfo(1, "S").source:gsub("^@", "")
  local TAB = "pr-review-inbox"
  local opts = { key = nil, watch_key = nil, hold_key = nil, args = {}, label = "PR review inbox", auto_review = nil }
  local KNOWN = { key = true, watch_key = true, hold_key = true, args = true, label = true, auto_review = true }

  local function shell_quote(s)
    return "'" .. s:gsub("'", "'\\''") .. "'"
  end

  local function show(ctx, session_id)
    if ctx.origin == "key" or ctx.origin == "palette" then
      pcall(rex.client.queue, "session.select", { session_id = session_id })
    end
  end

  -- The session with a tab, or a pane, labelled `label`, if any. The
  -- watcher's pane keeps its label in the combined inbox (inbox.lua), where
  -- the tab is shared.
  local function session_with_tab(label)
    local list = rex.call("session.attach_all", { event_scope = "session" })
    for _, s in ipairs((list and list.sessions) or {}) do
      local view = rex.session.view{ session_id = s.session_id }
      for _, w in ipairs((view and view.windows) or {}) do
        -- Any case: a repo's name in a link may differ in case from GitHub's.
        if w.label and w.label:lower() == label:lower() then return s.session_id end
        for _, layer in ipairs(w.layers or {}) do
          for _, b in ipairs(layer.blocks or {}) do
            if b.label == label then return s.session_id end
          end
        end
      end
    end
  end

  -- The watcher's pane, for session.create or session.new_split.
  local function watcher_block()
    local args = {}
    for k, v in pairs(opts.args) do args[k] = v end
    -- So the watcher can say which key acts on what it lists.
    if opts.key then args.picker_key = opts.key:gsub(">", " ") end
    if opts.auto_review then args.auto = true end
    args.path = path_arg(args.path)
    local line = "rex do " .. shell_quote(SCRIPT)
    local names = {}
    for k in pairs(args) do names[#names + 1] = k end
    table.sort(names)
    for _, k in ipairs(names) do line = line .. " " .. shell_quote(k .. "=" .. tostring(args[k])) end
    return { flavor = "com.superlogical.terminal.shell", label = TAB,
             options = { cwd = HOME, initial_input = line .. "\r" } }
  end

  -- The watcher's session, started if it isn't running. Doesn't switch to it.
  -- Set by a module that shows this watcher in its own session (inbox.lua):
  -- a function that starts that session if needed and returns its ID.
  local host = nil

  local function ensure_watcher()
    if host then return host() end
    local existing = session_with_tab(TAB)
    if existing then return existing end
    local s, err = rex.call("session.create", {
      label = opts.label,
      initial_windows = { { window_label = TAB, layout = { block = watcher_block() } } },
    })
    if s == nil then error(err, 0) end
    return s.session_id
  end

  rex.action{
    name = "claude_pr_inbox_watch",
    title = "Claude: Show PR Review Inbox",
    description = "Switch to the PR review inbox watcher, starting it if needed.",
    category = "Claude",
    run = function(ctx)
      local session_id = ensure_watcher()
      show(ctx, session_id)
      return { session_id = session_id }
    end,
  }

  -- Run detached by `rex do -e`: starts reviews one after another. Rex stops an
  -- action after 30 seconds, which a few reviews can fill; from a script each
  -- one gets 30 seconds of its own. What didn't start goes back to
  -- claude_pr_inbox to show, since a script can't ask or show anything.
  local STARTER = [[
local failed = {}
for _, url in ipairs(rex.args.prs) do
  local r, err = rex.invoke("claude_review", { pr = url, stage = rex.args.stage })
  if r == nil then failed[#failed + 1] = { pr = url, error = tostring(err or "no checkout was picked") } end
end
if #failed > 0 then
  rex.exec{ "rex", "--timeout", "600s", "do", "claude_pr_inbox", "--args", rex.json.encode({ failed = failed }) }
end
]]

  -- Lists the reviews that didn't start, each a { pr, error }, with why.
  local function show_failed(failed)
    local items = {}
    for _, f in ipairs(failed) do
      items[#items + 1] = { id = f.pr, title = (f.pr:gsub("^https://github%.com/", "")),
        subtitle = tostring(f.error), icon = "branch" }
    end
    rex.ui.pick{
      title = #items .. (#items == 1 and " review didn't start" or " reviews didn't start"),
      items = items, confirm = "OK",
    }
  end

  rex.action{
    name = "claude_pr_inbox",
    title = "Claude: Pick PR Reviews…",
    description = "Pick PRs waiting on your review, then start or stage their review sessions.",
    category = "Claude",
    args = {
      prs = "array?",       -- PR links, skipping the picker
      stage = "boolean?",   -- with prs: stage instead of starting
      dry_run = "boolean?", -- only list what's waiting
      failed = "array?",    -- only show these reviews that didn't start: { pr, error } each
    },
    run = function(ctx, args)
      if args.failed then return show_failed(args.failed) end
      ensure_watcher()
      local urls, stage = args.prs, args.stage == true
      local prs
      if urls == nil then
        local err
        prs, err = review_requests(opts.args.scope or "me", opts.args.bots == true)
        if prs == nil then error("gh: " .. err, 0) end
        local checkouts = rex.invoke("claude_review_checkouts") or {}
        local items = {}
        for _, p in ipairs(prs) do
          local key = p.repo .. "#" .. p.number
          local detail = nil
          if session_with_tab("review " .. key) then detail = "session open"
          elseif not checkouts[p.owner_repo:lower()] then detail = "no local checkout" end
          items[#items + 1] = {
            id = p.url, title = p.title, icon = "branch",
            subtitle = key .. " · " .. p.author, detail = detail,
          }
        end
        if args.dry_run then return items end
        if #items == 0 then return { waiting = 0 } end
        urls = rex.ui.pick{
          title = "Pick reviews", placeholder = "Filter", items = items,
          multiple = true, confirm = "Next",
        }
        if urls == nil or #urls == 0 then return end
        local mode = rex.ui.pick{
          title = #urls .. (#urls == 1 and " review" or " reviews"),
          items = {
            { id = "start", title = "Start now", icon = "terminal",
              subtitle = "Claude starts reviewing in each PR's session" },
            { id = "stage", title = "Stage them", icon = "clock",
              subtitle = "Each session waits with the review command typed; press Return to start" },
          },
        }
        if mode == nil then return end
        stage = mode == "stage"
      end

      if #urls > 1 then
        local h, err = rex.exec.start({ "rex", "do", "-e", STARTER, "--args",
          rex.json.encode({ prs = urls, stage = stage }) },
          { env = { PATH = PATH }, detach = true, stdout = false, stderr = false })
        if h == nil then error("couldn't start the reviews: " .. tostring(err), 0) end
        return { stage = stage, starting = #urls }
      end

      local done, failed = {}, {}
      for _, url in ipairs(urls) do
        local r, err = rex.invoke("claude_review", { pr = url, stage = stage })
        if r == nil then err = err or "no checkout was picked" end
        done[#done + 1] = { pr = url, session_id = r and r.session_id,
          existing = r and r.existing, error = err }
        if r == nil then failed[#failed + 1] = { pr = url, error = err } end
      end
      -- Say what didn't start, and why, rather than leaving it out silently.
      if #failed > 0 and args.prs == nil then show_failed(failed) end
      return { stage = stage, reviews = done, failed = #failed }
    end,
  }

  -- First-pass reviews -----------------------------------------------------
  --
  -- With auto_review set, the watcher runs claude_pr_auto_review on every
  -- check. Each PR waiting on you gets an unattended review (claude_review
  -- auto=true) of each new head commit, within the limits: auto_review.max at
  -- once in all, and auto_review.per_repo["owner/repo"] (or .default) per
  -- repository. The review records what it did in AUTO_LOG (see review.lua).
  -- Posting a review takes the PR out of GitHub's "review requested" list, so
  -- PRs with a posted first pass stay on the board until you review them
  -- yourself or they close.

  local STATE_DIR = (os.getenv("XDG_STATE_HOME") or (HOME .. "/.local/state")) .. "/rex-workflows"
  local AUTO_STATE = STATE_DIR .. "/pr-auto-review.json"
  local AUTO_LOG = STATE_DIR .. "/pr-auto-reviews.jsonl"
  -- One file per held PR (<owner>__<repo>__<n>, lower case): you post that PR's
  -- review yourself. The command that posts first passes must check it; see
  -- the reviews workflow's README.
  local HOLD_DIR = STATE_DIR .. "/pr-holds"

  local function hold_path(owner_repo, number)
    return HOLD_DIR .. "/" .. (owner_repo:gsub("/", "__") .. "__" .. number):lower()
  end

  local function is_held(owner_repo, number)
    local f = io.open(hold_path(owner_repo, number), "r")
    if f then f:close() end
    return f ~= nil
  end
  -- A run counts as busy this long after it starts, before its Claude reports.
  local STARTING = 600
  -- Rex stops an action after 30 seconds, counting the actions it runs. No new
  -- review starts once this many have passed; the rest wait for the next check.
  local START_BY = 12
  local ACTION_LIMIT = 30

  local function read_file(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
  end

  local function decode(s)
    local ok, v = pcall(rex.json.decode, s)
    if ok then return v end
  end

  -- "owner/repo#n" (lower case) -> { heads = { [sha] = last record },
  -- ids = { [review node id] = true }, first_post = ISO time of the first post }
  local function read_log()
    local out = {}
    for line in (read_file(AUTO_LOG) or ""):gmatch("[^\n]+") do
      local r = decode(line)
      if type(r) == "table" and r.repo and r.number and r.head then
        local key = (r.repo .. "#" .. r.number):lower()
        local e = out[key] or { heads = {}, ids = {} }
        e.heads[r.head] = r
        if r.posted and r.node_id then
          e.ids[r.node_id] = true
          e.first_post = e.first_post or r.at
        end
        out[key] = e
      end
    end
    return out
  end

  -- Written whole, then moved into place, so a stop midway can't leave half a file.
  local function save_auto_state(state)
    run{ "mkdir", "-p", STATE_DIR }
    local f = io.open(AUTO_STATE .. ".tmp", "w")
    if f == nil then return end
    f:write(rex.json.encode(state))
    f:close()
    os.rename(AUTO_STATE .. ".tmp", AUTO_STATE)
  end

  -- What GitHub says about each PR, by URL, asked 8 at a time.
  local function view_prs(urls)
    local out = {}
    for first = 1, #urls, 8 do
      local started = {}
      for i = first, math.min(first + 7, #urls) do
        started[urls[i]] = rex.exec.start(
          { "gh", "pr", "view", urls[i], "--json", "headRefOid,isDraft,state,reviews" },
          { env = { PATH = PATH }, timeout = 10 })
      end
      for url, h in pairs(started) do
        local r = h:wait()
        out[url] = r and r.ok and decode(r.stdout) or nil
      end
    end
    return out
  end

  local me
  local function login()
    if me == nil then
      local r = run({ "gh", "api", "user", "-q", ".login" }, { timeout = 15 })
      if not (r and r.ok) then error("gh api user failed", 0) end
      me = r.stdout:gsub("%s+$", "")
    end
    return me
  end

  -- The state of the Claude in a session, from its program status, or nil.
  local function claude_state(session_id)
    local view = rex.session.view{ session_id = session_id }
    for _, w in ipairs((view and view.windows) or {}) do
      for _, layer in ipairs(w.layers or {}) do
        for _, b in ipairs(layer.blocks or {}) do
          local st = rex.block.call("com.superlogical.terminal", "program_status",
            { session_id = session_id, block_id = b.block_id })
          for _, r in ipairs((st and st.records) or {}) do
            if (r.id == nil or r.id == "") and r.effective_app == "claude-code" then return r.state end
          end
        end
      end
    end
  end

  local function limit_for(owner_repo)
    local per = opts.auto_review.per_repo or {}
    for k, v in pairs(per) do
      if k ~= "default" and k:lower() == owner_repo then return v end
    end
    return per.default or 2
  end

  -- What a recorded outcome says on the board. `open` counts what the review
  -- left unverified, so a soft verdict never reads like a solid one.
  local function outcome(r)
    local open = tonumber(r.open) or 0
    local unverified = open > 0 and (", " .. open .. " unverified") or ""
    if r.dismissed then
      return { text = "🤖 approval dismissed" .. (r.answer and (": " .. r.answer) or "") .. unverified, url = r.url }
    end
    if r.approved then
      return { text = "🤖 approved with your OK (" .. (r.comments or 0) .. " comments" .. unverified .. ")",
               url = r.url, posted = true }
    end
    if r.posted then
      return { text = "🤖 first pass posted (" .. (r.comments or 0) .. " comments" .. unverified .. ")",
               url = r.url, posted = true }
    end
    if r.draft then
      return { text = "🤖 draft review ready for you (" .. (r.comments or 0) .. " comments" .. unverified .. ")",
               url = r.url }
    end
    if r.refused then return { text = "🤖 post refused; see its session" } end
    if r.held then return { text = "🤖 first pass held: its comments wait in its session" .. unverified } end
    if r.dry_run and r.comments then
      return { text = "🤖 dry run: would post " .. r.comments .. " comments" .. unverified }
    end
    -- The verdict's first sentence, e.g. "YES, approve once X is verified".
    local verdict = r.verdict and r.verdict:match("^%**([^.]+)") or "nothing to post"
    return { text = "🤖 first pass: " .. verdict .. unverified, soft = open > 0 }
  end

  rex.action{
    name = "claude_pr_auto_review",
    title = "Claude: Run First-Pass PR Reviews",
    description = "Start unattended first-pass reviews of the PRs waiting on you, within the limits.",
    category = "Claude",
    args = {
      prs = "array?",       -- the PRs waiting on you, as the watcher found them
      dry_run = "boolean?", -- only say what it would start
    },
    run = function(ctx, args)
      if not opts.auto_review then error("auto_review isn't set in pr_inbox.setup", 0) end
      local began = os.time()
      local prs = args.prs
      if prs == nil then
        local err
        prs, err = review_requests(opts.args.scope or "me", opts.args.bots == true)
        if prs == nil then error("gh: " .. err, 0) end
      end
      local my_login = login()
      local state = decode(read_file(AUTO_STATE) or "") or {}
      state.prs = state.prs or {}
      local log = read_log()
      local now = os.time()

      -- The PRs waiting on you, then those with a first pass that left
      -- GitHub's list because of it.
      local order, cands = {}, {}
      for _, p in ipairs(prs) do
        cands[p.url] = { pr = p }
        order[#order + 1] = p.url
      end
      for url, rec in pairs(state.prs) do
        if not cands[url] and rec.pr then
          cands[url] = { pr = rec.pr, extra = true }
          order[#order + 1] = url
        end
      end

      local views = view_prs(order)
      local statuses, extra, want = {}, {}, {}
      local busy = { total = 0, repo = {} }
      for _, url in ipairs(order) do
        local c, p = cands[url], cands[url].pr
        local rec = state.prs[url]
        local repo = p.owner_repo:lower()
        local lg = log[(repo .. "#" .. p.number):lower()] or { heads = {}, ids = {} }
        local v = views[url]
        if type(v) ~= "table" then
          statuses[url] = { text = "🤖 couldn't read the PR" }
          if c.extra then extra[#extra + 1] = p end
        else
          -- A review of your own, submitted after the first pass.
          local reviewed = false
          for _, rv in ipairs(v.reviews or {}) do
            if rv.author and rv.author.login == my_login and rv.state ~= "PENDING" and not lg.ids[rv.id]
                and lg.first_post and (rv.submittedAt or "") > lg.first_post then
              reviewed = true
            end
          end
          if v.state ~= "OPEN" or (c.extra and (reviewed or not lg.first_post)) then
            state.prs[url] = nil
          else
            if c.extra then extra[#extra + 1] = p end
            if rec then rec.pr = p end
            local head = v.headRefOid
            local done = lg.heads[head]
            -- A draft with the supervisor: the review isn't done, and it still
            -- holds its place, since pushback can send it back to work.
            local waiting = done ~= nil and done.awaiting ~= nil
            -- A review that has posted or recorded its result and asks you
            -- something in its session (approve? post for real?). It holds
            -- no slot; once its session is closed, its result shows.
            local asking = waiting and done.awaiting == "you"
            local ask = asking and done.ask
            local sid = session_with_tab("review " .. p.repo .. "#" .. p.number)
            if waiting and not (asking and sid == nil) then done = nil end
            -- A start that was cut off: with a session it did start; without
            -- one, after the action's time is up, it never did, so it's due again.
            if rec and rec.starting then
              if sid then rec.starting = nil
              elseif now - (rec.started_at or 0) >= ACTION_LIMIT then rec, state.prs[url] = nil, nil end
            end
            local cstate = sid and claude_state(sid)
            local mine = rec and rec.started_head == head and not done
            local running = mine and not asking and (rec.starting or (sid ~= nil
              and (cstate == "working" or waiting or now - (rec.started_at or 0) < STARTING)))
            if running then
              busy.total = busy.total + 1
              busy.repo[repo] = (busy.repo[repo] or 0) + 1
            end
            if v.isDraft then statuses[url] = { text = "draft: no first pass" }
            elseif done then statuses[url] = outcome(done)
            elseif asking then
              statuses[url] = { text = "🤖 needs your OK in its session: "
                .. (ask == "approve" and "approve it?" or "post it for real?") }
            elseif mine and sid and cstate == "blocked" then statuses[url] = { text = "🤖 first pass stuck: needs you in its session" }
            elseif running and waiting and cstate ~= "working" then
              statuses[url] = { text = "🤖 first pass with the supervisor" }
            elseif running then statuses[url] = { text = "🤖 first pass running" }
            elseif mine and sid then statuses[url] = { text = "🤖 first pass ended without a result" }
            elseif mine then statuses[url] = { text = "🤖 first pass closed before a result" }
            elseif sid then statuses[url] = { text = "🤖 session open: no first pass of the new head" }
            else want[#want + 1] = { url = url, pr = p, head = head } end
          end
        end
      end

      local max = opts.auto_review.max or 3
      for _, w in ipairs(want) do
        local repo = w.pr.owner_repo:lower()
        if busy.total >= max or (busy.repo[repo] or 0) >= limit_for(repo) then
          statuses[w.url] = { text = "🤖 first pass queued" }
        elseif args.dry_run then
          statuses[w.url] = { text = "🤖 would start a first pass" }
          busy.total = busy.total + 1
          busy.repo[repo] = (busy.repo[repo] or 0) + 1
        elseif os.time() - began >= START_BY then
          statuses[w.url] = { text = "🤖 first pass queued" }
        else
          -- Saved before it starts, so a review that starts just as time runs
          -- out isn't forgotten.
          local before = state.prs[w.url]
          local rec = { pr = w.pr, started_head = w.head, started_at = os.time(), starting = true }
          state.prs[w.url] = rec
          save_auto_state(state)
          local res, err = rex.invoke("claude_review", { pr = w.url, auto = true })
          if res and res.session_id and not res.existing then
            rec.starting = nil
            statuses[w.url] = { text = "🤖 first pass running", started = true }
            busy.total = busy.total + 1
            busy.repo[repo] = (busy.repo[repo] or 0) + 1
          else
            state.prs[w.url] = before
            statuses[w.url] = { text = "🤖 first pass didn't start: " .. tostring(err or "a session is open") }
          end
        end
      end

      for _, url in ipairs(order) do
        local p = cands[url].pr
        if statuses[url] and is_held(p.owner_repo, p.number) then statuses[url].held = true end
      end

      if not args.dry_run then
        save_auto_state(state)
      end
      return { statuses = statuses, extra = extra }
    end,
  }

  -- Holding a PR ------------------------------------------------------------

  -- "https://github.com/o/r/pull/12" or "o/r#12" -> { owner_repo, number, url }
  local function parse_pr(text)
    text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local owner, repo, n = text:match("github%.com/([%w._-]+)/([%w._-]+)/pull/(%d+)")
    if owner == nil then owner, repo, n = text:match("^([%w._-]+)/([%w._-]+)#(%d+)$") end
    if owner == nil then return nil end
    return { owner_repo = owner .. "/" .. repo, number = tonumber(n),
             url = "https://github.com/" .. owner .. "/" .. repo .. "/pull/" .. n }
  end

  -- The PR a review session is for: its "review <repo>#N" tab, and the GitHub
  -- origin of the folder its terminal is in (the PR's worktree).
  local function pr_of_session(session_id)
    rex.call("session.attach_all", { event_scope = "session" })
    local view = rex.session.view{ session_id = session_id }
    for _, w in ipairs((view and view.windows) or {}) do
      local n = (w.label or ""):match("^review [%w._-]+#(%d+)$")
      for _, layer in ipairs((n and w.layers) or {}) do
        for _, b in ipairs(layer.blocks or {}) do
          local p = rex.block.call("com.superlogical.terminal", "process",
            { session_id = session_id, block_id = b.block_id })
          local cwd = p and ((p.foreground and p.foreground.cwd) or (p.child and p.child.cwd))
          local r = cwd and run({ "git", "-C", cwd, "remote", "get-url", "origin" }, { timeout = 5 })
          local repo = r and r.ok and r.stdout:gsub("%s+$", ""):gsub("%.git$", ""):match("github%.com[:/](.+)$")
          if repo then return parse_pr(repo .. "#" .. n) end
        end
      end
    end
  end

  rex.action{
    name = "claude_pr_hold",
    title = "Claude: Hold Posting…",
    description = "Stop first-pass reviews posting on a PR, so you post its review yourself. Run it again to release.",
    category = "Claude",
    args = {
      pr = "string?",         -- a PR link or owner/repo#N; default: this review session's PR, else asks
      release = "boolean?",   -- true: release the hold
    },
    run = function(ctx, args)
      local pr
      if args.pr then
        pr = parse_pr(args.pr)
        if pr == nil then error(args.pr .. ": not a GitHub pull request link", 0) end
      elseif ctx.session_id then
        pr = pr_of_session(ctx.session_id)
      end
      if pr == nil then
        -- Not in a review session: pick from the inbox, first passes included.
        local prs = review_requests(opts.args.scope or "me", opts.args.bots == true) or {}
        local state = decode(read_file(AUTO_STATE) or "") or {}
        local seen = {}
        for _, p in ipairs(prs) do seen[p.url] = true end
        for url, rec in pairs(state.prs or {}) do
          if not seen[url] and rec.pr then prs[#prs + 1] = rec.pr end
        end
        local items = {}
        for _, p in ipairs(prs) do
          items[#items + 1] = { id = p.url, title = p.title, icon = "branch",
            subtitle = p.repo .. "#" .. p.number .. " · " .. p.author,
            detail = is_held(p.owner_repo, p.number) and "held: you post" or nil }
        end
        local url = rex.ui.pick{ title = "Hold posting on which PR?", placeholder = "Filter, or paste a PR link",
          items = items, allow_other = true }
        if url == nil then return end
        pr = parse_pr(type(url) == "table" and url.text or url)
        if pr == nil then error("not a GitHub pull request link", 0) end
      end

      local path = hold_path(pr.owner_repo, pr.number)
      local name = pr.owner_repo .. "#" .. pr.number
      local release = args.release
      if release == nil and is_held(pr.owner_repo, pr.number) then
        -- Already held: from a key or the palette, offer to release it.
        if ctx.origin ~= "key" and ctx.origin ~= "palette" then return { pr = pr.url, held = true } end
        local choice = rex.ui.pick{ title = name .. " is held for you", items = {
          { id = "keep", title = "Keep holding it", subtitle = "First passes won't post on it", icon = "hand.raised" },
          { id = "release", title = "Release it", subtitle = "First passes post on it again", icon = "arrow.uturn.backward" },
        } }
        if choice ~= "release" then return { pr = pr.url, held = true } end
        release = true
      end
      if release then
        run{ "rm", "-f", path }
        return { pr = pr.url, held = false }
      end
      run{ "mkdir", "-p", HOLD_DIR }
      local f = io.open(path, "w")
      if f == nil then error("can't write " .. path, 0) end
      f:write(os.date("!%Y-%m-%dT%H:%M:%SZ") .. "\n")
      f:close()
      return { pr = pr.url, held = true }
    end,
  }

  -- For the combined inbox (inbox.lua).
  M.TAB = TAB
  M.watcher_block = watcher_block

  -- Show the watcher in another module's session, which `start` starts if
  -- needed and returns: this module's actions then start or show that one.
  function M.host_in(start) host = start end

  function M.setup(user)
    for k, v in pairs(user or {}) do
      if not KNOWN[k] then error("pr_inbox.setup: unknown option " .. k, 2) end
      opts[k] = v
    end
    if opts.auto_review ~= nil and opts.auto_review ~= false then
      if type(opts.auto_review) ~= "table" then
        error("pr_inbox.setup: auto_review is a table, e.g. { max = 3, per_repo = { default = 2 } }", 2)
      end
      for k in pairs(opts.auto_review) do
        if k ~= "max" and k ~= "per_repo" then error("pr_inbox.setup: unknown auto_review option " .. k, 2) end
      end
    else
      opts.auto_review = nil
    end
    set_path(opts.args.path)
    if opts.key then rex.bind(opts.key, "claude_pr_inbox") end
    if opts.watch_key then rex.bind(opts.watch_key, "claude_pr_inbox_watch") end
    if opts.hold_key then rex.bind(opts.hold_key, "claude_pr_hold") end
    return M
  end

  return M
end

-- Running as a script -------------------------------------------------------

local every = tonumber(rex.args.every) or 300
local prepare = rex.args.prepare == true
local cleanup = rex.args.cleanup ~= false
local scope = rex.args.scope or "me"
local bots = rex.args.bots == true
local auto = rex.args.auto == true
local picker = rex.args.picker_key
set_path(rex.args.path)

local STATE_DIR = (os.getenv("XDG_STATE_HOME") or (HOME .. "/.local/state")) .. "/rex-workflows"

-- Only the newest watcher runs. It claims this file at start, and one that's been
-- replaced (its pane closing, a new one started) stops at its next check,
-- so two never start the same reviews.
local OWNER_FILE = STATE_DIR .. "/pr-inbox.owner"
local owner = (rex.block_id or "") .. " " .. os.time() .. " " .. tostring({}):match("%x+$")
rex.exec{ "mkdir", "-p", STATE_DIR }
do
  local f = assert(io.open(OWNER_FILE, "w"))
  f:write(owner .. "\n")
  f:close()
end
local function stop_if_replaced()
  local f = io.open(OWNER_FILE, "r")
  if f == nil then return end
  local claim = f:read("*l")
  f:close()
  if claim == nil or claim == owner then return end
  io.write("\27[H\27[JA newer PR review inbox is running, so this one stopped.\n")
  io.flush()
  rex.stop(0)
end

-- Terminal UI ----------------------------------------------------------------

-- The terminal's own 16 colors, so the board follows its theme.
local C = { reset = "\27[0m", bold = "\27[1m", dim = "\27[2m", reverse = "\27[7m",
  red = "\27[31m", green = "\27[32m", yellow = "\27[33m", blue = "\27[34m",
  magenta = "\27[35m", cyan = "\27[36m" }
local function paint(style, s) return style .. s .. C.reset end

local CHAR = "[%z\1-\127\194-\244][\128-\191]*"   -- one UTF-8 character
local function len(s) local n = 0; for _ in s:gmatch(CHAR) do n = n + 1 end; return n end
-- Length as shown: without color codes and hyperlink targets.
local function vlen(s) return len((s:gsub("\27%[[%d;]*m", ""):gsub("\27%]8;;[^\7]*\7", ""))) end
local function fit(s, n)
  if len(s) <= n then return s end
  if n < 2 then return "" end
  local out, i = {}, 0
  for ch in s:gmatch(CHAR) do
    i = i + 1
    if i >= n then break end
    out[#out + 1] = ch
  end
  return table.concat(out) .. "…"
end

-- A terminal hyperlink (OSC 8): clickable where the terminal supports it.
local function link(url, text) return "\27]8;;" .. url .. "\7" .. (text or url) .. "\27]8;;\7" end
local function short_url(url) return (url:gsub("^https?://", "")) end
-- A link that switches Rex to a session, from its full ID ("session:…").
local function session_link(id, text) return link("rex://session/" .. id, text) end

-- The terminal's width and height, from Rex. The width is one short of the
-- edge so lines never wrap.
local function size()
  local r = rex.block_id and rex.block.call("com.superlogical.terminal", "size", { block_id = rex.block_id })
  return math.max(((r and r.columns) or 100) - 1, 40), (r and r.rows) or 40
end

-- Draw lines over the last frame, at most h of them, with no newline after
-- the last. Writing past the bottom row would scroll the board's top into
-- scrollback on every redraw, so this never does; it also empties
-- scrollback, which holds nothing worth keeping here.
local function draw(lines, h)
  local shown = {}
  for i = 1, math.min(#lines, h) do shown[i] = lines[i] .. "\27[K" end
  io.write("\27[H" .. table.concat(shown, "\r\n") .. "\27[J\27[3J")
  io.flush()
end

-- Add blocks (lists of lines) to out while they fit in h rows, in order.
-- Blocks marked `item` are counted: when some don't fit, the last row says
-- how many, through more(n).
local function stack(out, h, blocks, more)
  local total, shown = 0, 0
  for _, b in ipairs(blocks) do if b.item then total = total + 1 end end
  for _, b in ipairs(blocks) do
    local after = total - shown - (b.item and 1 or 0)
    if #out + #b + (after > 0 and 1 or 0) > h then break end
    for _, line in ipairs(b) do out[#out + 1] = line end
    if b.item then shown = shown + 1 end
  end
  if shown < total then out[#out + 1] = more(total - shown) end
end

-- left and right ends of one line w wide.
local function spread(left, right, w)
  return left .. string.rep(" ", math.max(w - vlen(left) - vlen(right), 1)) .. right
end

-- "2026-11-23T17:35:36.164Z" -> seconds since the epoch. Plain arithmetic on
-- the UTC fields, so neither the local zone nor daylight saving time matters.
local function epoch(iso)
  local y, mo, d, h, mi, s = (iso or ""):match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not y then return nil end
  y, mo, d = tonumber(y), tonumber(mo), tonumber(d)
  if mo <= 2 then y = y - 1 end
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local doy = math.floor((153 * ((mo + 9) % 12) + 2) / 5) + d - 1
  local days = era * 146097 + yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy - 719468
  return days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)
end
local function ago(t)
  if not t then return "" end
  local d = os.time() - t
  if d < 60 then return "now" end
  if d < 3600 then return math.floor(d / 60) .. "m ago" end
  if d < 86400 then return math.floor(d / 3600) .. "h ago" end
  return math.floor(d / 86400) .. "d ago"
end
local function countdown(t)
  local d = math.max(t - os.time(), 0)
  if d >= 60 then return math.floor(d / 60) .. "m" end
  return d .. "s"
end
local function bar(frac, n)
  local k = math.floor(math.max(0, math.min(1, frac)) * n + 0.5)
  return string.rep("▰", k) .. string.rep("▱", n - k)
end
local function keycap(k) return paint(C.reverse .. C.bold, " " .. k .. " ") end

-- A rounded box w wide, with `title` and `right` on its top border.
local function box(out, w, title, right, body)
  local head = "╭─ " .. title .. " "
  local tail = right and (" " .. right .. " ─╮") or "─╮"
  out[#out + 1] = paint(C.dim, "╭─ ") .. paint(C.bold .. C.cyan, title)
    .. paint(C.dim, " " .. string.rep("─", math.max(w - len(head) - len(tail), 0)) .. tail)
  for _, text in ipairs(body) do
    out[#out + 1] = paint(C.dim, "│ ") .. text
      .. string.rep(" ", math.max(w - 4 - vlen(text), 0)) .. paint(C.dim, " │")
  end
  out[#out + 1] = paint(C.dim, "╰" .. string.rep("─", w - 2) .. "╯")
end

-- A time as people say it, in local time: "5:19pm", or "5:19pm MST" with zone.
local function clock(t, zone)
  local h = tonumber(os.date("%H", t))
  local s = ((h % 12 == 0) and 12 or h % 12) .. os.date(":%M", t) .. (h < 12 and "am" or "pm")
  return zone and (s .. " " .. os.date("%Z", t)) or s
end
-- Problems from the last 30 minutes that the cards don't show (a worktree
-- that couldn't be made, a failed cleanup), oldest first.
local problems = {}
local function problem(msg)
  problems[#problems + 1] = { at = os.time(), msg = msg }
  while #problems > 5 do table.remove(problems, 1) end
end
-- The current problems that fit in `room` rows, in red; nothing when none.
local function show_problems(out, w, room)
  local now, list = os.time(), {}
  for _, p in ipairs(problems) do
    if now - p.at < 1800 then list[#list + 1] = p end
  end
  local n = math.min(#list, room - 1)
  if n < 1 then return end
  out[#out + 1] = ""
  for i = #list - n + 1, #list do
    local at = clock(list[i].at)
    out[#out + 1] = paint(C.red, " ✗ " .. at .. "  " .. fit(list[i].msg, w - 5 - len(at)))
  end
end

local items, checked, failure = {}, nil, nil

local function render()
  local w, h = size()
  local out = {}
  local n = #items
  local count = n > 0
    and (paint(C.bold .. C.yellow, "● " .. n) .. paint(C.dim, n == 1 and " PR waiting on you" or " PRs waiting on you"))
    or paint(C.bold .. C.green, checked and "✓ nothing waiting on you" or "")
  local timing = checked
    and (paint(C.dim, "next check in " .. countdown(checked + every) .. "  ") .. paint(C.cyan, bar((os.time() - checked) / every, 8)))
    or paint(C.cyan, "checking GitHub…")
  local body = {
    spread(count, timing, w - 4),
    keycap(picker or "Claude: Pick PR Reviews…") .. paint(C.dim, "  pick reviews to start or stage"),
  }
  if failure then body[#body + 1] = paint(C.red, "✗ gh failed: " .. fit(failure, w - 20)) end
  box(out, w, "PR REVIEW INBOX", checked and ("checked " .. clock(checked, true)) or nil, body)

  local cards = {}
  for _, p in ipairs(items) do
    local tag = ""
    if p.auto and p.auto.held then tag = paint(C.yellow, "✋ held: you post") .. " " end
    if p.session then tag = tag .. paint(C.green, session_link(p.session, "▶ session open")) .. " "
    elseif not p.checkout then tag = tag .. paint(C.red, "✗ no local checkout") .. " " end
    cards[#cards + 1] = { item = true, "",
      spread(" " .. paint(C.yellow, "●") .. " " .. paint(C.bold, p.repo .. "#" .. p.number),
        paint(C.dim, p.author .. " · " .. ago(epoch(p.created_at))) .. " ", w),
      "   " .. fit(p.title, w - 4),
      spread("   " .. paint(C.blue, "↗ " .. link(p.url, short_url(p.url))), tag, w),
    }
    if p.auto then
      local card = cards[#cards]
      local style = (p.auto.posted and C.magenta) or (p.auto.soft and C.yellow) or C.dim
      card[#card + 1] = "   " .. paint(style, fit(p.auto.text, w - 4))
    end
  end
  stack(out, h, cards, function(k)
    return paint(C.dim, fit(" + " .. k .. " more, listed by "
      .. (picker or "Claude: Pick PR Reviews…"), w))
  end)
  show_problems(out, w, h - #out)
  draw(out, h)
end

-- Status records ---------------------------------------------------------------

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

-- Report a program status record (OSC 7501). Text is stripped of control
-- characters, which the protocol refuses.
local function report(f)
  local parts = { "state=" .. f.state }
  if f.kind then parts[#parts + 1] = "kind=" .. f.kind end
  if f.id then parts[#parts + 1] = "id=" .. f.id end
  if f.app then parts[#parts + 1] = "app=" .. f.app end
  if f.title then parts[#parts + 1] = "title=" .. b64(f.title:gsub("%c", " "):sub(1, 180)) end
  if f.msg then parts[#parts + 1] = "msg=" .. b64(f.msg:gsub("%c", " "):sub(1, 1500)) end
  io.write("\27]7501;" .. table.concat(parts, ":") .. "\7")
  io.flush()
end

-- Set each PR's `session` to the ID of its open review session, or nil. A
-- review session is found by its tab label, "review repo#N".
local function mark_sessions(prs)
  if #prs == 0 then return end
  local ids = {}
  local list = rex.call("session.attach_all", { event_scope = "session" })
  for _, s in ipairs((list and list.sessions) or {}) do
    local view = rex.session.view{ session_id = s.session_id }
    for _, w in ipairs((view and view.windows) or {}) do
      -- Any case: a repo's name in a link may differ in case from GitHub's.
      local label = w.label and w.label:lower()
      if label and ids[label] == nil then ids[label] = s.session_id end
    end
  end
  for _, p in ipairs(prs) do
    p.session = ids[("review " .. p.repo .. "#" .. p.number):lower()]
  end
end

-- Checking -------------------------------------------------------------------

local shown = {}       -- record id -> "repo#N"

-- First-pass reviews: start what's due, and keep PRs whose first pass was
-- posted (which takes them out of GitHub's list) until you review them.
-- Returns the PRs to show, newest first.
local function first_passes(prs)
  local res, aerr = rex.invoke("claude_pr_auto_review", { prs = prs })
  if res == nil then
    problem("first passes: " .. tostring(aerr))
    return prs
  end
  local all = {}
  for _, p in ipairs(prs) do all[#all + 1] = p end
  for _, p in ipairs(res.extra or {}) do all[#all + 1] = p end
  -- The PRs kept after their first pass left GitHub's list come back
  -- unordered; sort them in with the rest (ISO times sort as strings).
  table.sort(all, function(a, b) return (a.created_at or "") > (b.created_at or "") end)
  local statuses = res.statuses or {}
  for _, p in ipairs(all) do
    p.auto = statuses[p.url]
  end
  return all
end

local waiting = {}   -- the PRs GitHub listed as waiting at the last check

local function poll()
  stop_if_replaced()
  local prs, err = review_requests(scope, bots)
  if prs == nil then
    failure = err
    report{ state = "error", app = "pr-reviews", msg = "gh search failed; see the terminal" }
    render()
    return
  end
  failure = nil

  waiting = prs
  if auto then prs = first_passes(prs) end

  local checkouts = rex.invoke("claude_review_checkouts") or {}
  local now = {}
  for _, p in ipairs(prs) do
    local name = p.repo .. "#" .. p.number
    p.checkout = checkouts[p.owner_repo:lower()] ~= nil
    local id = ("pr/" .. p.repo .. "-" .. p.number):gsub("[^%w_.+/-]", "-")
    now[id] = name
    if not shown[id] then
      report{ state = "blocked", kind = "question", id = id, app = "pr-reviews",
              title = name, msg = p.title .. " (" .. p.author .. ")" }
      if prepare and p.checkout then
        local res, perr = rex.invoke("claude_review", { pr = p.url, prepare = true })
        if not (res and (res.worktree or res.existing)) then problem(name .. " worktree: " .. tostring(perr)) end
      end
    end
  end
  for id, name in pairs(shown) do
    if not now[id] then
      report{ state = "clear", id = id }
    end
  end
  shown = now
  if cleanup then
    local res, cerr = rex.invoke("claude_review_cleanup", { closed = true })
    if res == nil and cerr then problem("cleanup failed: " .. cerr) end
    for _, f in ipairs((res and res.failed) or {}) do
      problem("couldn't remove " .. f.path .. ": " .. tostring(f.error))
    end
  end
  mark_sessions(prs)
  items, checked = prs, os.time()
  report{ state = "idle", app = "pr-reviews",
          msg = #prs .. (#prs == 1 and " PR waiting on your review" or " PRs waiting on your review") }
  render()
end

render()
poll()
rex.every(every, poll)

-- Every 15 seconds: redraw, which keeps the countdown and ages current, look
-- again at which PRs have a session open, so their links stay good, and
-- when a first pass recorded something (the log grew), show it now rather
-- than at the next check.
local AUTO_LOG = STATE_DIR .. "/pr-auto-reviews.jsonl"
local log_size
local function log_grew()
  local f = io.open(AUTO_LOG, "rb")
  if f == nil then return false end
  local n = f:seek("end")
  f:close()
  local grew = log_size ~= nil and n ~= log_size
  log_size = n
  return grew
end
rex.every(15, function()
  stop_if_replaced()
  if auto and log_grew() and checked then
    local before = {}
    for _, p in ipairs(items) do before[p.url] = p end
    local fresh, missing = first_passes(waiting), false
    for _, p in ipairs(fresh) do
      local b = before[p.url]
      if b then p.checkout = b.checkout else missing = true end
    end
    if missing then
      local checkouts = rex.invoke("claude_review_checkouts") or {}
      for _, p in ipairs(fresh) do
        if before[p.url] == nil then
          p.checkout = checkouts[p.owner_repo:lower()] ~= nil
        end
      end
    end
    items = fresh
  end
  mark_sessions(items)
  render()
end)
-- rex do prints a "listening" line once the script is set up; draw over it.
rex.after(0.5, render)
