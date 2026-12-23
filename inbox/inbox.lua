-- One Rex session for both inboxes: the PR review inbox watcher on top and the
-- support inbox watcher below it, in an "inbox" tab, and one picker for PRs and
-- tickets.
--
-- Load it from init.lua, after the pr_inbox and support_inbox blocks:
--
--   require("inbox").setup{
--     key = "ctrl+space>a",              -- Claude: Pick From Inbox…
--     watch_key = "ctrl+space>shift+a",  -- Claude: Show Inbox
--     ratio = 0.5,                       -- the PR board's share of the height
--   }
--
-- "Claude: Show Inbox" (claude_inbox_watch) switches to the inbox session,
-- starting it if needed. Watchers already running in their own sessions are
-- closed and started again in it; their state is kept in files, so nothing is
-- lost. Each inbox's own actions (its picker, "Show … Inbox") start and show
-- this session instead of a watcher session of their own, so you can drop
-- their watch_key bindings.
--
-- "Claude: Pick From Inbox…" (claude_inbox) lists the PRs waiting on your
-- review and the support tickets together. Tick any mix; for tickets, pick a
-- prompt; then start or stage a session for each, as the two inboxes' own
-- pickers do.

local M = {}

local TAB = "inbox"
local opts = { key = nil, watch_key = nil, label = "inbox", ratio = 0.5 }
local KNOWN = { key = true, watch_key = true, label = true, ratio = true }

-- The two inboxes, set up in init.lua before this.
local function inboxes()
  local pr, support = package.loaded["pr_inbox"], package.loaded["support_inbox"]
  if type(pr) ~= "table" or not pr.watcher_block then
    error("inbox needs the pr_inbox block in init.lua, before the inbox block", 0)
  end
  if type(support) ~= "table" or not support.watcher_block then
    error("inbox needs the support_inbox block in init.lua, before the inbox block", 0)
  end
  return pr, support
end

-- The session with a tab labelled label, if any.
local function session_with_tab(label)
  local list = rex.call("session.attach_all", { event_scope = "session" })
  for _, s in ipairs((list and list.sessions) or {}) do
    local view = rex.session.view{ session_id = s.session_id }
    for _, w in ipairs((view and view.windows) or {}) do
      if w.label == label then return s.session_id end
    end
  end
end

local function show(ctx, session_id)
  if ctx.origin == "key" or ctx.origin == "palette" then
    pcall(rex.client.queue, "session.select", { session_id = session_id })
  end
end

-- The inbox session, started if it isn't running.
local function ensure()
  local existing = session_with_tab(TAB)
  if existing then return existing end
  local pr, support = inboxes()
  -- Build both panes first: a setup error then leaves the running watchers alone.
  local left, right = pr.watcher_block(), support.watcher_block()
  -- Watchers running in their own sessions move here.
  for _, m in ipairs{ pr, support } do
    local old = session_with_tab(m.TAB)
    if old then rex.call("session.destroy", { session_id = old }) end
  end
  local s, err = rex.call("session.create", {
    label = opts.label,
    initial_windows = { {
      window_label = TAB,
      layout = { split = { direction = "vertical", ratio = opts.ratio,
        before = { block = left }, after = { block = right } } },
    } },
  })
  if s == nil then error(err, 0) end
  return s.session_id
end

rex.action{
  name = "claude_inbox_watch",
  title = "Claude: Show Inbox",
  description = "Switch to the inbox: the PR review inbox above the support inbox.",
  category = "Claude",
  run = function(ctx)
    local session_id = ensure()
    show(ctx, session_id)
    return { session_id = session_id }
  end,
}

rex.action{
  name = "claude_inbox",
  title = "Claude: Pick From Inbox…",
  description = "Pick PRs and support tickets together, then start or stage a Claude session for each.",
  category = "Claude",
  args = {
    dry_run = "boolean?",   -- only list what's waiting
  },
  run = function(ctx, args)
    local _, support = inboxes()
    ensure()
    local prs, perr = rex.invoke("claude_pr_inbox", { dry_run = true })
    local tickets = rex.invoke("claude_support_inbox", { dry_run = true })
    if prs == nil then error("PR review inbox: " .. tostring(perr), 0) end
    prs = (#prs > 0) and prs or {}
    tickets = (tickets and tickets.tickets) or {}

    -- Tickets that need you, then PRs, then the other tickets.
    local items = {}
    local function add(list, kind, keep)
      for _, it in ipairs(list) do
        if keep(it) then
          items[#items + 1] = { id = it.id, title = it.title, icon = it.icon, detail = it.detail,
                                subtitle = kind .. " · " .. (it.subtitle or "") }
        end
      end
    end
    add(tickets, "Ticket", function(t) return t.icon == "person" end)
    add(prs, "PR", function() return true end)
    add(tickets, "Ticket", function(t) return t.icon ~= "person" end)
    if args.dry_run then return items end
    if #items == 0 then return { waiting = 0 } end

    local chosen = rex.ui.pick{ title = "Inbox", placeholder = "Filter", items = items,
                                multiple = true, confirm = "Next" }
    if chosen == nil or #chosen == 0 then return end
    local urls, ids = {}, {}
    for _, id in ipairs(chosen) do
      if id:match("^https://") then urls[#urls + 1] = id else ids[#ids + 1] = id end
    end

    local prompt
    if #ids > 0 then
      local list = {}
      for i, p in ipairs(support.prompts()) do list[#list + 1] = { id = tostring(i), title = p.title } end
      local id = rex.ui.pick{ title = #ids .. (#ids == 1 and " ticket" or " tickets"), items = list }
      if id == nil then return end
      prompt = tonumber(id)
    end
    local mode = rex.ui.pick{
      title = #chosen .. (#chosen == 1 and " item" or " items"),
      items = {
        { id = "start", title = "Start now", icon = "terminal",
          subtitle = "Claude starts on each one in its own session" },
        { id = "stage", title = "Stage them", icon = "clock",
          subtitle = "Each session waits with its command typed; press Return to start" },
      },
    }
    if mode == nil then return end
    local stage = mode == "stage"

    -- Each inbox starts its own; what didn't start is listed here, with why.
    -- With several PRs, the PR inbox starts them in the background and lists
    -- its own.
    local result, failed = { stage = stage }, {}
    local function fail(id, err)
      failed[#failed + 1] = { id = id, title = (id:gsub("^https://github%.com/", "")),
        subtitle = tostring(err), icon = id:match("^https://") and "branch" or "person" }
    end
    if #urls > 0 then
      local r, err = rex.invoke("claude_pr_inbox", { prs = urls, stage = stage })
      result.reviews = r
      if r == nil then for _, url in ipairs(urls) do fail(url, err) end end
      for _, d in ipairs((r and r.reviews) or {}) do
        if d.session_id == nil then fail(d.pr, d.error) end
      end
    end
    if #ids > 0 then
      local r, err = rex.invoke("claude_support_inbox", { tickets = ids, prompt = prompt, stage = stage })
      result.tickets = r
      if r == nil then for _, id in ipairs(ids) do fail(id, err) end end
      for _, o in ipairs((r and r.opened) or {}) do
        if o.session_id == nil then fail(o.ticket, o.error) end
      end
    end
    if #failed > 0 then
      rex.ui.pick{ title = #failed .. (#failed == 1 and " item" or " items") .. " didn't start",
                   items = failed, confirm = "OK" }
    end
    return result
  end,
}

function M.setup(user)
  for k, v in pairs(user or {}) do
    if not KNOWN[k] then error("inbox.setup: unknown option " .. k, 2) end
    opts[k] = v
  end
  if type(opts.ratio) ~= "number" or opts.ratio <= 0.1 or opts.ratio >= 0.9 then
    error("inbox.setup: ratio is a fraction between 0.1 and 0.9", 2)
  end
  if opts.key then rex.bind(opts.key, "claude_inbox") end
  if opts.watch_key then rex.bind(opts.watch_key, "claude_inbox_watch") end
  -- The two inboxes' own actions (their pickers, "Show … Inbox") start and
  -- show this session, never a watcher session of their own.
  local pr, support = inboxes()
  pr.host_in(ensure)
  support.host_in(ensure)
  return M
end

return M
