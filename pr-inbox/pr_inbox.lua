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
  HOME .. "/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin" }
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
  local opts = { key = nil, watch_key = nil, args = {}, label = "PR review inbox" }
  local KNOWN = { key = true, watch_key = true, args = true, label = true }

  local function shell_quote(s)
    return "'" .. s:gsub("'", "'\\''") .. "'"
  end

  local function show(ctx, session_id)
    if ctx.origin == "key" or ctx.origin == "palette" then
      pcall(rex.client.queue, "session.select", { session_id = session_id })
    end
  end

  -- The session with a tab labelled `label`, if any.
  local function session_with_tab(label)
    local list = rex.call("session.attach_all", { event_scope = "session" })
    for _, s in ipairs((list and list.sessions) or {}) do
      local view = rex.session.view{ session_id = s.session_id }
      for _, w in ipairs((view and view.windows) or {}) do
        if w.label == label then return s.session_id end
      end
    end
  end

  -- The watcher's session, started if it isn't running. Doesn't switch to it.
  local function ensure_watcher()
    local existing = session_with_tab(TAB)
    if existing then return existing end
    local args = {}
    for k, v in pairs(opts.args) do args[k] = v end
    -- So the watcher can say which key acts on what it lists.
    if opts.key then args.picker_key = opts.key:gsub(">", " ") end
    args.path = path_arg(args.path)
    local line = "rex do " .. shell_quote(SCRIPT)
    local names = {}
    for k in pairs(args) do names[#names + 1] = k end
    table.sort(names)
    for _, k in ipairs(names) do line = line .. " " .. shell_quote(k .. "=" .. tostring(args[k])) end
    local s, err = rex.call("session.create", {
      label = opts.label,
      initial_windows = { {
        window_label = TAB,
        layout = { block = { flavor = "com.superlogical.terminal.shell", label = TAB,
          options = { cwd = HOME, initial_input = line .. "\r" } } },
      } },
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

  rex.action{
    name = "claude_pr_inbox",
    title = "Claude: Pick PR Reviews…",
    description = "Pick PRs waiting on your review, then start or stage their review sessions.",
    category = "Claude",
    args = {
      prs = "array?",       -- PR links, skipping the picker
      stage = "boolean?",   -- with prs: stage instead of starting
      dry_run = "boolean?", -- only list what's waiting
    },
    run = function(ctx, args)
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

      local done, failed = {}, {}
      for _, url in ipairs(urls) do
        local r, err = rex.invoke("claude_review", { pr = url, stage = stage })
        done[#done + 1] = { pr = url, session_id = r and r.session_id,
          existing = r and r.existing, error = err }
        if r == nil then
          failed[#failed + 1] = { id = url, title = url:gsub("^https://github%.com/", ""),
            subtitle = tostring(err), icon = "branch" }
        end
      end
      -- Say which didn't start, and why, rather than leaving them out silently.
      if #failed > 0 and args.prs == nil then
        rex.ui.pick{
          title = #failed .. (#failed == 1 and " review didn't start" or " reviews didn't start"),
          items = failed, confirm = "OK",
        }
      end
      return { stage = stage, reviews = done, failed = #failed }
    end,
  }

  function M.setup(user)
    for k, v in pairs(user or {}) do
      if not KNOWN[k] then error("pr_inbox.setup: unknown option " .. k, 2) end
      opts[k] = v
    end
    set_path(opts.args.path)
    if opts.key then rex.bind(opts.key, "claude_pr_inbox") end
    if opts.watch_key then rex.bind(opts.watch_key, "claude_pr_inbox_watch") end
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
local picker = rex.args.picker_key
set_path(rex.args.path)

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

local UTC_OFFSET = os.time() - os.time(os.date("!*t"))
-- "2026-11-23T17:35:36.164Z" -> seconds since the epoch.
local function epoch(iso)
  local y, mo, d, h, mi, s = (iso or ""):match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not y then return nil end
  return os.time{ year = tonumber(y), month = tonumber(mo), day = tonumber(d),
    hour = tonumber(h), min = tonumber(mi), sec = tonumber(s) } + UTC_OFFSET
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

-- A section heading: "── Label ─────".
local function rule(label, w, style)
  return paint(style, "── " .. label .. " ") .. paint(C.dim, string.rep("─", math.max(w - len(label) - 4, 0)))
end

local ICON = { new = { "✦", C.yellow }, updated = { "↻", C.cyan }, done = { "✓", C.green },
               removed = { "−", C.green }, failed = { "✗", C.red }, info = { "·", C.dim } }
local events = {}   -- the last few changes, oldest first
local function event(kind, msg)
  events[#events + 1] = { time = os.date("%H:%M"), kind = kind, msg = msg }
  while #events > 8 do table.remove(events, 1) end
end
-- The newest events that fit in `room` rows, under a heading.
local function recent(out, w, room)
  local n = math.min(#events, room - 2)
  if n < 1 then return end
  out[#out + 1] = ""
  out[#out + 1] = rule("Recent", w, C.dim)
  for i = #events - n + 1, #events do
    local e = events[i]
    local icon = ICON[e.kind] or ICON.info
    out[#out + 1] = " " .. paint(C.dim, e.time) .. "  " .. paint(icon[2], icon[1]) .. " "
      .. fit(e.msg, w - 10)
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
  box(out, w, "PR REVIEW INBOX", checked and ("checked " .. os.date("%H:%M", checked)) or nil, body)

  local cards = {}
  for _, p in ipairs(items) do
    local tag = ""
    if p.session then tag = paint(C.green, "▶ session open") .. " "
    elseif not p.checkout then tag = paint(C.red, "✗ no local checkout") .. " " end
    cards[#cards + 1] = { item = true, "",
      spread(" " .. paint(C.yellow, "●") .. " " .. paint(C.bold, p.repo .. "#" .. p.number),
        paint(C.dim, p.author .. " · " .. ago(epoch(p.created_at))) .. " ", w),
      "   " .. fit(p.title, w - 4),
      spread("   " .. paint(C.blue, "↗ " .. link(p.url, short_url(p.url))), tag, w),
    }
  end
  stack(out, h, cards, function(k)
    return paint(C.dim, fit(" + " .. k .. " more, listed by "
      .. (picker or "Claude: Pick PR Reviews…"), w))
  end)
  recent(out, w, h - #out)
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

-- Whether a review session is open for "repo#N", found by its tab label.
local function session_open(name)
  local list = rex.call("session.attach_all", { event_scope = "session" })
  for _, s in ipairs((list and list.sessions) or {}) do
    local view = rex.session.view{ session_id = s.session_id }
    for _, w in ipairs((view and view.windows) or {}) do
      if w.label == "review " .. name then return true end
    end
  end
  return false
end

-- Checking -------------------------------------------------------------------

local shown = {}   -- record id -> "repo#N"

local function poll()
  local prs, err = review_requests(scope, bots)
  if prs == nil then
    failure = err
    event("failed", "gh failed")
    report{ state = "error", app = "pr-reviews", msg = "gh search failed; see the terminal" }
    render()
    return
  end
  failure = nil
  local checkouts = rex.invoke("claude_review_checkouts") or {}
  local now = {}
  for _, p in ipairs(prs) do
    local name = p.repo .. "#" .. p.number
    p.checkout = checkouts[p.owner_repo:lower()] ~= nil
    local id = ("pr/" .. p.repo .. "-" .. p.number):gsub("[^%w_.+/-]", "-")
    now[id] = name
    p.session = session_open(name)
    if not shown[id] then
      report{ state = "blocked", kind = "question", id = id, app = "pr-reviews",
              title = name, msg = p.title .. " (" .. p.author .. ")" }
      event("new", name .. "  " .. p.title)
      if prepare then
        local res, perr = rex.invoke("claude_review", { pr = p.url, prepare = true })
        if res and res.worktree then event("info", name .. " worktree ready")
        elseif not (res and res.existing) then event("failed", name .. " worktree: " .. tostring(perr)) end
      end
    end
  end
  for id, name in pairs(shown) do
    if not now[id] then
      report{ state = "clear", id = id }
      event("done", name .. " no longer waiting on you")
    end
  end
  shown = now
  if cleanup then
    local res, cerr = rex.invoke("claude_review_cleanup", { closed = true })
    if res then
      for _, path in ipairs(res.removed or {}) do event("removed", "worktree " .. path:gsub("^.*/", "") .. " removed") end
    elseif cerr then
      event("failed", "cleanup failed: " .. cerr)
    end
  end
  items, checked = prs, os.time()
  report{ state = "idle", app = "pr-reviews",
          msg = #prs .. (#prs == 1 and " PR waiting on your review" or " PRs waiting on your review") }
  render()
end

render()
poll()
rex.every(every, poll)
rex.every(15, render)   -- keeps the countdown and ages current
-- rex do prints a "listening" line once the script is set up; draw over it.
rex.after(0.5, render)
