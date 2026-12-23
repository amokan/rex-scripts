-- A support inbox for Rex: the Front tickets in a shared inbox that are still
-- open or waiting. Load it from init.lua:
--
--   require("support_inbox").setup{
--     key = "ctrl+space>s",                 -- Claude: Pick Support Tickets…
--     watch_key = "ctrl+space>shift+s",     -- Claude: Show Support Inbox
--     check_key = "ctrl+space>c",           -- Claude: Check Support Inbox Now
--     inbox = "inb_xxxx",                   -- the Front inbox to watch
--     workspace = "support",                -- launch.lua workspace for tickets
--     prompts = {                           -- {ticket}, {conversation}, {subject}, {status}
--       { title = "Look into it", prompt = "Look at Front ticket `{ticket}`." },
--     },
--     args = { every = 900 },               -- the watcher's arguments, below
--   }
--
-- "Claude: Pick Support Tickets…" (claude_support_inbox) starts the watcher in
-- a "support inbox" session if it isn't running, then lists the tickets it last
-- saw, those that need you first. Tick some, pick a prompt, and start or stage
-- a Claude session for each (through launch.lua's claude_launch, so a ticket
-- that already has a session goes back to it).
-- "Claude: Show Support Inbox" (claude_support_inbox_watch) switches to the
-- watcher. "Claude: Check Support Inbox Now" (claude_support_inbox_check) has
-- it check Front at once, for example after you resolve a ticket. It also
-- checks at once by itself when a ticket you were working on stops being under
-- way (its session closed, or its export ended).
--
-- Rex can't call MCP servers, so the watcher asks a headless Claude, with only
-- Front's read tools allowed, to list the inbox's tickets through the Front MCP
-- connector. Each check lists the inbox's conversations by ticket status, one
-- search per open or waiting status, so it finds every such ticket however
-- old, including those Front rules archived, and replaces the saved list.
--
-- A ticket "needs you" when its ticket status category is "open", it's
-- assigned to you, or to nobody while you're on call (always, without
-- on-call settings), and nothing is under way on it: no launch session open
-- for it and no export running. It's then a "blocked" status
-- item in the watcher's terminal; other open and waiting tickets are "idle"
-- items. One that would need you but has work under way is listed under
-- "Working on", until the customer writes after the team's last reply: each
-- check reads the newest messages of the tickets under way, and one with an
-- unanswered customer message needs you again.
--
-- Watcher arguments (rex do ./support_inbox.lua inbox=inb_xxxx every=900):
--   inbox       the Front inbox ID (required)
--   every       seconds between checks (default 900)
--   working_every
--               seconds between checks while a ticket has work under way
--               (default: on_call_every)
--   on_call_every
--               seconds between checks while you're on call (default: every).
--               You're on call during your incident.io shifts when on_call=true,
--               and otherwise, or when that lookup fails, within on_call_hours
--               on on_call_days
--   on_call_hours
--               local hours, start-end, such as 10-16 (from 10:00 to 16:00)
--   on_call_days
--               days for on_call_hours, such as mon-fri or sat,sun
--               (default mon-fri)
--   on_call     true to read your shifts from incident.io (every 6 hours,
--               and when a shift ends), with the incident.io connector
--   incident_mcp
--               the incident.io MCP server's name in Claude Code's tool names
--               (default claude_ai_incident_io, the claude.ai connector)
--   model       the model for the checks (default haiku)
--   front_host  the host in ticket links (default app.frontapp.com); a Front
--               workspace's own, such as acme.frontapp.com, opens it directly
--   front_mcp   the Front MCP server's name in Claude Code's tool names,
--               mcp__<name>__<tool> (default claude_ai_Front_MCP, the claude.ai
--               connector "Front MCP")
--   highlight   a Lua pattern; ticket statuses whose lower-case name it matches
--               get their own color, e.g. highlight=fix
--   path        folders to search for claude before the usual ones,
--               <dir>[:<dir>...] (in init.lua, a string or a list)
--   export_command
--               the program that runs a ticket's export, such as
--               export.sh. A running process of it (or a script by that
--               name that an interpreter runs) whose command line holds the
--               ticket's ID marks the ticket "export running", with the last
--               line of the process's output file when it writes to one.
--
-- Needs Claude Code signed in with the Front connector, and a state folder at
-- ~/.local/state/rex-workflows (made if missing).

local HOME = os.getenv("HOME") or ""
local STATE_DIR = (os.getenv("XDG_STATE_HOME") or (HOME .. "/.local/state")) .. "/rex-workflows"
local STATE_FILE = STATE_DIR .. "/support-inbox.json"
local CHECK_NOW = STATE_DIR .. "/support-inbox-check-now"

local function read_state()
  local f = io.open(STATE_FILE, "r")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  return rex.json.decode(text)
end

-- Open tickets assigned to you or nobody need you; the rest are for reference.
local function needs_me(t, me)
  return t.category == "open" and (t.assignee == nil or t.assignee == me)
end

-- Loaded from init.lua --------------------------------------------------------

if rex.args == nil then
  local M = {}
  local SCRIPT = debug.getinfo(1, "S").source:gsub("^@", "")
  local TAB = "support-inbox"
  local opts = { key = nil, watch_key = nil, check_key = nil, inbox = nil, workspace = nil,
                 prompts = {}, args = {}, label = "support inbox" }
  local KNOWN = { key = true, watch_key = true, check_key = true, inbox = true, workspace = true,
                  prompts = true, args = true, label = true }

  local function shell_quote(s)
    return "'" .. s:gsub("'", "'\\''") .. "'"
  end

  local function show(ctx, session_id)
    if ctx.origin == "key" or ctx.origin == "palette" then
      pcall(rex.client.queue, "session.select", { session_id = session_id })
    end
  end

  -- The session with a tab, or a pane, labelled label. The watcher's pane
  -- keeps its label in the combined inbox (inbox.lua), where the tab is shared.
  local function session_with_tab(label)
    local list = rex.call("session.attach_all", { event_scope = "session" })
    for _, s in ipairs((list and list.sessions) or {}) do
      local view = rex.session.view{ session_id = s.session_id }
      for _, w in ipairs((view and view.windows) or {}) do
        if w.label == label then return s.session_id end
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
    if not opts.inbox then error("support_inbox.setup needs `inbox`, a Front inbox ID", 0) end
    if not opts.workspace then error("support_inbox.setup needs `workspace`, a launch workspace", 0) end
    local args = { inbox = opts.inbox }
    for k, v in pairs(opts.args) do args[k] = v end
    if type(args.path) == "table" then args.path = table.concat(args.path, ":") end
    -- So the watcher can say which key acts on what it lists.
    if opts.key then args.picker_key = opts.key:gsub(">", " ") end
    args.workspace = opts.workspace
    local names = {}
    for k in pairs(args) do names[#names + 1] = k end
    table.sort(names)
    -- --all: it hears other sessions' events, to notice a ticket's session closing.
    local line = "rex do --all " .. shell_quote(SCRIPT)
    for _, k in ipairs(names) do line = line .. " " .. shell_quote(k .. "=" .. tostring(args[k])) end
    return { flavor = "com.superlogical.terminal.shell", label = TAB,
             options = { cwd = HOME, initial_input = line .. "\r" } }
  end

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

  local function fill(template, t)
    return (template:gsub("{([%w_]+)}", function(k) return t[k] or "{" .. k .. "}" end))
  end

  rex.action{
    name = "claude_support_inbox_check",
    title = "Claude: Check Support Inbox Now",
    description = "Have the support inbox watcher check Front at once, starting it if needed.",
    category = "Claude",
    run = function()
      local session_id = ensure_watcher()
      rex.exec{ "mkdir", "-p", STATE_DIR }
      local f = io.open(CHECK_NOW, "w")
      if f == nil then error("can't write " .. CHECK_NOW, 0) end
      f:write(os.date("!%Y-%m-%dT%H:%M:%SZ") .. "\n")
      f:close()
      return { session_id = session_id, queued = true }
    end,
  }

  rex.action{
    name = "claude_support_inbox_watch",
    title = "Claude: Show Support Inbox",
    description = "Switch to the support inbox watcher, starting it if needed.",
    category = "Claude",
    run = function(ctx)
      local session_id = ensure_watcher()
      show(ctx, session_id)
      return { session_id = session_id }
    end,
  }

  rex.action{
    name = "claude_support_inbox",
    title = "Claude: Pick Support Tickets…",
    description = "Pick open support tickets, then start or stage a Claude session for each.",
    category = "Claude",
    args = {
      tickets = "array?",    -- ticket IDs, skipping the ticket picker
      prompt = "integer?",   -- which of `prompts`, skipping that picker
      stage = "boolean?",    -- type the prompt without sending it
      dry_run = "boolean?",  -- only list the tickets
    },
    run = function(ctx, args)
      if not opts.workspace then error("support_inbox.setup needs `workspace`, a launch workspace", 0) end
      ensure_watcher()
      local state = read_state()
      if state == nil then
        error("the support inbox hasn't finished its first check yet; try again in a minute", 0)
      end
      local by_id, list, open = {}, {}, {}
      for _, t in ipairs(state.tickets or {}) do
        by_id[t.ticket] = t
        list[#list + 1] = t
        open[t.ticket] = session_with_tab(opts.workspace .. " " .. t.ticket) ~= nil
      end
      -- Tickets that need you and have no session yet come first.
      local function waits(t)
        -- The watcher's view, which knows whether you're on call and what's under way.
        if t.needs ~= nil then return t.needs end
        return needs_me(t, state.me) and not open[t.ticket]
      end
      table.sort(list, function(a, b)
        local na, nb = waits(a), waits(b)
        if na ~= nb then return na end
        return a.updated_at > b.updated_at
      end)

      local chosen = args.tickets
      if chosen == nil then
        local items = {}
        for _, t in ipairs(list) do
          items[#items + 1] = {
            id = t.ticket, title = t.subject, icon = waits(t) and "person" or "clock",
            subtitle = t.ticket .. " · " .. t.status .. " · " .. (t.assignee or "unassigned"),
            detail = open[t.ticket] and "session open" or nil,
          }
        end
        if args.dry_run then return { checked_at = state.checked_at, tickets = items } end
        if #items == 0 then return { tickets = 0 } end
        chosen = rex.ui.pick{
          title = "Support tickets (checked " .. (state.checked_at_local or state.checked_at) .. ")",
          placeholder = "Filter", items = items, multiple = true, confirm = "Next",
        }
        if chosen == nil or #chosen == 0 then return end
      end

      local index, stage = args.prompt, args.stage == true
      if index == nil then
        local items = {}
        for i, p in ipairs(opts.prompts) do
          items[#items + 1] = { id = tostring(i), title = p.title }
        end
        local id = rex.ui.pick{ title = #chosen .. (#chosen == 1 and " ticket" or " tickets"), items = items }
        if id == nil then return end
        index = tonumber(id)
        local mode = rex.ui.pick{
          title = opts.prompts[index].title,
          items = {
            { id = "start", title = "Start now", icon = "terminal",
              subtitle = "Claude starts on each ticket" },
            { id = "stage", title = "Stage them", icon = "clock",
              subtitle = "Each session waits with the prompt typed; press Return to send" },
          },
        }
        if mode == nil then return end
        stage = mode == "stage"
      end
      local template = opts.prompts[index]
      if template == nil then error("no prompt " .. tostring(index), 0) end

      local opened = {}
      for _, id in ipairs(chosen) do
        local t = by_id[id] or { ticket = id }
        local r, err = rex.invoke("claude_launch", {
          workspace = opts.workspace, item = t.ticket,
          prompt = fill(template.prompt, t), send = not stage,
        })
        opened[#opened + 1] = { ticket = t.ticket, session_id = r and r.session_id,
          existing = r and r.existing, error = err }
      end
      -- Say which didn't start, and why, when a person picked them.
      local failed = {}
      for _, o in ipairs(opened) do
        if o.session_id == nil then
          failed[#failed + 1] = { id = o.ticket, title = o.ticket, subtitle = tostring(o.error), icon = "person" }
        end
      end
      if #failed > 0 and args.tickets == nil then
        rex.ui.pick{
          title = #failed .. (#failed == 1 and " ticket didn't start" or " tickets didn't start"),
          items = failed, confirm = "OK",
        }
      end
      return { stage = stage, opened = opened, failed = #failed }
    end,
  }

  -- For the combined inbox (inbox.lua).
  M.TAB = TAB
  M.watcher_block = watcher_block
  M.prompts = function() return opts.prompts end

  -- Show the watcher in another module's session, which `start` starts if
  -- needed and returns: this module's actions then start or show that one.
  function M.host_in(start) host = start end

  function M.setup(user)
    for k, v in pairs(user or {}) do
      if not KNOWN[k] then error("support_inbox.setup: unknown option " .. k, 2) end
      opts[k] = v
    end
    if opts.key then rex.bind(opts.key, "claude_support_inbox") end
    if opts.watch_key then rex.bind(opts.watch_key, "claude_support_inbox_watch") end
    if opts.check_key then rex.bind(opts.check_key, "claude_support_inbox_check") end
    return M
  end

  return M
end

-- Running as a script -------------------------------------------------------

local inbox = rex.args.inbox
if not inbox then error("give the Front inbox: inbox=inb_xxxx", 0) end
local every = tonumber(rex.args.every) or 900
local on_call_every = tonumber(rex.args.on_call_every) or every
local working_every = tonumber(rex.args.working_every) or on_call_every
local on_call_lookup = rex.args.on_call == true or rex.args.on_call == "true"
local incident_mcp = rex.args.incident_mcp or "claude_ai_incident_io"
local on_call_hours, on_call_days
do
  local a, b = tostring(rex.args.on_call_hours or ""):match("^(%d+)%-(%d+)$")
  if a then on_call_hours = { tonumber(a), tonumber(b) } end
  local DAY = { sun = 0, mon = 1, tue = 2, wed = 3, thu = 4, fri = 5, sat = 6 }
  on_call_days = {}
  for part in tostring(rex.args.on_call_days or "mon-fri"):lower():gmatch("[^,%s]+") do
    local x, y = part:match("^(%a+)%-(%a+)$")
    if x and DAY[x] and DAY[y] then
      local d = DAY[x]
      for _ = 1, 7 do
        on_call_days[d] = true
        if d == DAY[y] then break end
        d = (d + 1) % 7
      end
    elseif DAY[part] then on_call_days[DAY[part]] = true
    else error("on_call_days: use day names, such as mon-fri or sat,sun", 0) end
  end
end
local model = rex.args.model or "haiku"
local front_host = rex.args.front_host or "app.frontapp.com"
local front_mcp = rex.args.front_mcp or "claude_ai_Front_MCP"
local highlight = rex.args.highlight

-- Rex runs scripts with only the system folders on PATH, so claude isn't
-- found there. Commands get a fuller one, with the `path` argument's first.
local PATH
do
  local dirs = {}
  for d in tostring(rex.args.path or ""):gmatch("[^:]+") do dirs[#dirs + 1] = (d:gsub("^~/", HOME .. "/")) end
  for _, d in ipairs{ "/opt/homebrew/bin", "/usr/local/bin", HOME .. "/.local/bin",
      HOME .. "/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin" } do
    dirs[#dirs + 1] = d
  end
  PATH = table.concat(dirs, ":")
end

local picker = rex.args.picker_key
local export_command = rex.args.export_command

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

-- A section heading: "── Label ─────".
local function rule(label, w, style)
  return paint(style, "── " .. label .. " ") .. paint(C.dim, string.rep("─", math.max(w - len(label) - 4, 0)))
end

-- A time as people say it, in local time: "5:19pm", or "5:19pm MST" with zone.
local function clock(t, zone)
  local h = tonumber(os.date("%H", t))
  local s = ((h % 12 == 0) and 12 or h % 12) .. os.date(":%M", t) .. (h < 12 and "am" or "pm")
  return zone and (s .. " " .. os.date("%Z", t)) or s
end
-- Problems from the last 30 minutes, such as a failed on-call lookup, oldest
-- first.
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

local function front_url(t) return "https://" .. front_host .. "/open/" .. t.conversation end

-- What the board shows besides the tickets.
local view = { checked = nil, cost = nil, busy = nil, failure = nil }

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

local SCHEMA = rex.json.encode({
  type = "object", required = { "me", "tickets", "activity" },
  properties = {
    me = { type = "string" },
    tickets = { type = "array", items = {
      type = "object",
      required = { "ticket", "conversation", "subject", "status", "category", "assignee", "updated_at" },
      properties = {
        ticket = { type = "string" }, conversation = { type = "string" },
        subject = { type = "string" }, status = { type = "string" },
        category = { type = "string" }, assignee = { type = { "string", "null" } },
        updated_at = { type = "string" },
      },
    } },
    activity = { type = "array", items = {
      type = "object", required = { "conversation", "last_inbound_at", "last_outbound_at" },
      properties = {
        conversation = { type = "string" },
        last_inbound_at = { type = { "string", "null" } },
        last_outbound_at = { type = { "string", "null" } },
      },
    } },
  },
})

-- Ask a headless Claude for every ticket in the inbox whose ticket status is
-- open or waiting, however old. Listing by ticket status finds them all, even
-- those Front rules archived, so each check gives the whole list. For the
-- conversations in `watch` (those with work under way), it also gives the
-- times of the newest customer message and the newest reply.
local function check(watch)
  local steps = {
    "List Front support tickets for the inbox " .. inbox .. ". Read-only: change nothing.",
    "1. Call get_my_identity; put its alias in \"me\".",
    "2. Call search_statuses with limit 100. Keep every status whose category is \"open\" or \"waiting\".",
    "3. For each kept status, call search_conversations with scope all_inboxes and filters {inboxId: "
      .. inbox .. ", statusId: <the status id>}, following nextCursor until it's absent. "
      .. "These calls don't depend on each other; make them together.",
    "Add an entry to \"tickets\" for every conversation from step 3: ticket = its first ticketIds "
      .. "value (or its id if none), conversation = id, subject, status = ticketStatus.name, "
      .. "category = ticketStatus.category, assignee = assigneeAlias (null if none), "
      .. "updated_at = updatedAt. Copy values exactly.",
  }
  local names = { "get_my_identity", "search_statuses", "search_conversations" }
  if #watch > 0 then
    steps[#steps + 1] = "4. For each of these conversations, call read_conversation with limit 20: "
      .. table.concat(watch, ", ") .. ". Add an entry to \"activity\" for each: conversation = its "
      .. "id, last_inbound_at = the timestamp of the newest entry whose kind is message_inbound, "
      .. "last_outbound_at = the timestamp of the newest entry whose kind is message_outbound "
      .. "(null when there's none in those entries). Copy values exactly."
    names[#names + 1] = "read_conversation"
  else
    steps[#steps + 1] = "Leave \"activity\" empty."
  end
  local prompt = table.concat(steps, "\n")
  local tools = {}
  for _, name in ipairs(names) do
    tools[#tools + 1] = "mcp__" .. front_mcp .. "__" .. name
  end
  tools = table.concat(tools, ",")
  local r, err = rex.exec({ "claude", "-p", "--model", model, "--output-format", "json",
    "--no-session-persistence", "--settings", '{"disableAllHooks":true}',
    -- dontAsk denies every tool that isn't allowed. Without it, the run takes the
    -- permission mode of your settings, where allowedTools may only skip a question.
    "--permission-mode", "dontAsk", "--allowedTools", tools,
    "--json-schema", SCHEMA, "--", prompt },
    -- No REX_* variables: the headless Claude isn't a Rex session to name.
    { timeout = 600, env = { PATH = PATH, REX_SESSION = false, REX_BLOCK = false } })
  if r == nil then return nil, err end
  local out = rex.json.decode(r.stdout)
  if not (r.ok and out and not out.is_error and out.structured_output) then
    return nil, (out and out.result) or r.stderr
  end
  return out.structured_output, out.total_cost_usd
end

local state = nil
do
  local f = io.open(STATE_FILE, "r")
  if f then state = rex.json.decode(f:read("*a")); f:close() end
end
if state and state.inbox ~= inbox then state = nil end

-- Only the newest watcher writes the state file. It claims it at start; a
-- watcher that's been replaced (its pane closing, a new one started) can run a
-- little longer, and must not then write its older list over the new one,
-- which the picker reads.
local OWNER_FILE = STATE_DIR .. "/support-inbox.owner"
local owner = (rex.block_id or "") .. " " .. os.time() .. " " .. tostring({}):match("%x+$")
rex.exec{ "mkdir", "-p", STATE_DIR }
do
  local f = assert(io.open(OWNER_FILE, "w"))
  f:write(owner .. "\n")
  f:close()
end
local function replaced()
  local f = io.open(OWNER_FILE, "r")
  if f == nil then return false end
  local claim = f:read("*l")
  f:close()
  return claim ~= nil and claim ~= owner
end

local function save()
  if replaced() then return end
  rex.exec{ "mkdir", "-p", STATE_DIR }
  local f = assert(io.open(STATE_FILE .. ".tmp", "w"))
  f:write(rex.json.encode(state, { indent = true }))
  f:close()
  os.rename(STATE_FILE .. ".tmp", STATE_FILE)
end

local shown = {}  -- record id -> true

-- A ticket status as a colored badge: open yellow, waiting blue, and magenta
-- for statuses that match `highlight`.
local function pill(t)
  local special = highlight and t.status:lower():find(highlight)
  local style = special and C.magenta or (t.category == "open" and C.yellow or C.blue)
  return paint(C.reverse .. style, " " .. t.status .. " ")
end

-- On call --------------------------------------------------------------------

-- Your shifts from incident.io: { checked = time, shifts = { {start, end} },
-- failed = time }. nil until the first lookup, or without on_call=true.
local shifts = nil

local SHIFT_SCHEMA = rex.json.encode({
  type = "object", required = { "shifts" },
  properties = { shifts = { type = "array", items = {
    type = "object", required = { "start_at", "end_at" },
    properties = { start_at = { type = "string" }, end_at = { type = "string" } },
  } } },
})

-- Ask a headless Claude for your current and next shift on every schedule.
local function look_up_shifts()
  local prompt = table.concat({
    "Read-only: change nothing.",
    "Call schedule_list with user \"me\", following next_cursor while has_more is true.",
    "For each schedule, add the user's in-progress shift and their next shift, if any, to "
      .. "\"shifts\" with their start_at and end_at copied exactly.",
  }, "\n")
  local r, err = rex.exec({ "claude", "-p", "--model", model, "--output-format", "json",
    "--no-session-persistence", "--settings", '{"disableAllHooks":true}',
    "--permission-mode", "dontAsk", "--allowedTools", "mcp__" .. incident_mcp .. "__schedule_list",
    "--json-schema", SHIFT_SCHEMA, "--", prompt },
    { timeout = 300, env = { PATH = PATH, REX_SESSION = false, REX_BLOCK = false } })
  if r == nil then return nil, err end
  local ok, out = pcall(rex.json.decode, r.stdout)
  if not (r.ok and ok and out and not out.is_error and out.structured_output) then
    return nil, (ok and out and out.result) or r.stderr
  end
  local list = {}
  for _, sh in ipairs(out.structured_output.shifts or {}) do
    local a, b = epoch(sh.start_at), epoch(sh.end_at)
    if a and b and b > os.time() then list[#list + 1] = { a, b } end
  end
  return list
end

-- Look the shifts up again every 6 hours, when a known shift has ended (the
-- list holds only the next one), and an hour after a failed lookup.
local function refresh_shifts()
  if not on_call_lookup then return end
  local now = os.time()
  if shifts and shifts.failed and now - shifts.failed < 3600 then return end
  if shifts and shifts.checked and now - shifts.checked < 600 then return end
  local due = shifts == nil or shifts.failed ~= nil or shifts.checked == nil
    or now - shifts.checked >= 6 * 3600
  for _, sh in ipairs((shifts and shifts.shifts) or {}) do
    if sh[2] <= now then due = true end
  end
  if not due then return end
  local list, err = look_up_shifts()
  if list == nil then
    shifts = shifts or {}
    shifts.failed = now
    shifts.checked = nil
    problem("on-call lookup failed: " .. tostring(err):gsub("%s+", " "):sub(1, 120))
    return
  end
  shifts = { checked = now, shifts = list }
end

-- The on_call_hours stretches on on_call_days from today on, as
-- { start, end } times, for the next 8 days.
local function hours_shifts()
  if not on_call_hours then return {} end
  local list = {}
  local t = os.date("*t")
  for i = 0, 7 do
    local day = os.time{ year = t.year, month = t.month, day = t.day + i, hour = 12 }
    if on_call_days[tonumber(os.date("%w", day))] then
      local d = os.date("*t", day)
      list[#list + 1] = {
        os.time{ year = d.year, month = d.month, day = d.day, hour = on_call_hours[1] },
        os.time{ year = d.year, month = d.month, day = d.day, hour = on_call_hours[2] } }
    end
  end
  return list
end

-- Your known shifts: incident.io's after a good lookup, else on_call_hours.
-- The second value says which: "incident.io", "hours", or nil for none.
local function known_shifts()
  if shifts and shifts.checked and not shifts.failed then return shifts.shifts, "incident.io" end
  if on_call_hours then return hours_shifts(), "hours" end
  -- The lookup failed, or hasn't run yet, and there are no hours to fall back
  -- on: the shifts it last found, if any. Otherwise you're not on call, so
  -- unassigned tickets don't all need you meanwhile.
  if on_call_lookup then return (shifts and shifts.shifts) or {}, "incident.io" end
  return {}, nil
end

-- Whether you're on call now; if so, when it ends, else when the next known
-- shift starts (nil if none is known).
local function on_call()
  local now = os.time()
  local list = known_shifts()
  local next_start
  for _, sh in ipairs(list) do
    if sh[1] <= now and now < sh[2] then return true, sh[2] end
    if sh[1] > now and (next_start == nil or sh[1] < next_start) then next_start = sh[1] end
  end
  return false, next_start
end

-- "45m", "3h 20m", "2d 17h".
local function span(d)
  d = math.max(d, 0)
  if d >= 86400 then return math.floor(d / 86400) .. "d " .. math.floor(d % 86400 / 3600) .. "h" end
  if d >= 3600 then return string.format("%dh %02dm", math.floor(d / 3600), math.floor(d % 3600 / 60)) end
  return math.max(math.floor(d / 60), 1) .. "m"
end

-- The header's on-call line, or nil when neither incident.io nor
-- on_call_hours is set up.
local function on_call_line(w)
  local _, source = known_shifts()
  if source == nil then return nil end
  local on, t = on_call()
  local stale = source == "incident.io" and not (shifts and shifts.checked)
  local from = paint(C.dim, " · " .. (stale and "incident.io lookup failed or pending"
    or source == "incident.io" and "from incident.io"
    or (on_call_lookup and "from on_call_hours; incident.io lookup failed" or "from on_call_hours")))
  local line
  if on then
    line = paint(C.bold .. C.magenta, "◉ on call") .. paint(C.dim, " · ends in ")
      .. paint(C.magenta, span(t - os.time())) .. paint(C.dim, " (" .. clock(t, true) .. ")")
  else
    line = paint(C.dim, "○ not on call · ")
      .. (t and (paint(C.dim, "next shift in ") .. span(t - os.time()) .. paint(C.dim, " (" .. os.date("%a", t):gsub("^%l", string.upper) .. " " .. clock(t, true) .. ")"))
        or paint(C.dim, "no shift known"))
  end
  -- Where it's from, when the pane is wide enough.
  if vlen(line .. from) <= w - 4 then line = line .. from end
  return line
end

-- Whether work is under way on a ticket: its launch session is open, or an
-- export for it is running.
local function under_way(t)
  return t.session or (view.exports and view.exports[t.ticket]) ~= nil
end

-- Whether a ticket is yours to pick up: assigned to you, or unassigned while
-- you're on call. Without on-call settings, unassigned tickets always are.
local function yours(t, me)
  if t.assignee == me then return true end
  local _, source = known_shifts()
  return source == nil or on_call()
end

-- Whether a ticket needs you now: it would (needs_me), and either you're
-- working on it and the customer wrote after the team's last reply, or
-- nothing is under way on it and it's yours to pick up.
local function needs_now(t, me)
  if not needs_me(t, me) then return false end
  if under_way(t) then return t.replied_at ~= nil end
  return yours(t, me)
end

-- Seconds until the next check: the shortest that applies now.
local function interval()
  local n = every
  if on_call() then n = math.min(n, on_call_every) end
  for _, t in ipairs((state and state.tickets) or {}) do
    if under_way(t) then n = math.min(n, working_every); break end
  end
  return n
end

local function render()
  local w, h = size()
  local out = {}
  local tickets = (state and state.tickets) or {}
  local me = state and state.me
  -- Tickets waiting on the customer need nothing until the customer replies,
  -- which opens them again, so they're only counted; one with a running
  -- export still gets a card.
  local mine, working, rest, waiting = {}, {}, {}, 0
  for _, t in ipairs(tickets) do
    if needs_now(t, me) then mine[#mine + 1] = t
    elseif needs_me(t, me) and under_way(t) then working[#working + 1] = t
    elseif t.category == "waiting" and not (view.exports and view.exports[t.ticket]) then waiting = waiting + 1
    else rest[#rest + 1] = t end
  end
  local newest = function(a, b) return a.updated_at > b.updated_at end
  table.sort(mine, newest)
  table.sort(working, newest)
  table.sort(rest, newest)

  local count = (#mine > 0 and paint(C.bold .. C.yellow, "● " .. #mine) .. paint(C.dim, " need you")
      or paint(C.bold .. C.green, "✓ none need you"))
    .. (#working > 0 and paint(C.green, "   ▶ " .. #working) .. paint(C.dim, " working on") or "")
    .. (#rest > 0 and paint(C.dim, "   ○ " .. #rest .. " more open") or "")
    .. (waiting > 0 and paint(C.dim, "   ⏸ " .. waiting .. (w >= 110 and " waiting on customer" or " waiting")) or "")
  local timing = view.busy and paint(C.cyan, "⟳ " .. view.busy)
    or (view.last_try and (paint(C.dim, "next check in " .. countdown(view.last_try + interval()) .. "  ")
      .. paint(C.cyan, bar((os.time() - view.last_try) / interval(), 8))) or "")
  -- In a narrow pane, shorten the timing until the line fits: no bar, then
  -- just the countdown.
  if not view.busy and view.last_try and vlen(count) + vlen(timing) + 1 > w - 4 then
    timing = paint(C.dim, "next check in " .. countdown(view.last_try + interval()))
    if vlen(count) + vlen(timing) + 1 > w - 4 then
      timing = paint(C.dim, "next " .. countdown(view.last_try + interval()))
    end
  end
  -- Counts and timing; then whether you're on call, with the last check's
  -- cost; then the picker's key.
  local cost = view.cost and paint(C.dim, string.format("last check $%.3f", view.cost)) or ""
  local pick = keycap(picker or "Claude: Pick Support Tickets…") .. paint(C.dim, "  pick tickets to work on")
  local oc = on_call_line(w - vlen(cost) - 2)
  local body = { spread(count, timing, w - 4) }
  if oc then
    body[#body + 1] = spread(oc, cost, w - 4)
    body[#body + 1] = pick
  else
    body[#body + 1] = spread(pick, cost, w - 4)
  end
  if view.failure then body[#body + 1] = paint(C.red, "✗ check failed: " .. fit(view.failure, w - 22)) end
  box(out, w, "SUPPORT INBOX", view.checked and ("checked " .. clock(view.checked, true)) or nil, body)

  local blocks = {}
  local function ticket(t, mark, style)
    blocks[#blocks + 1] = { item = true, "",
      spread(" " .. paint(style, mark) .. " " .. paint(C.bold, t.ticket) .. "  " .. pill(t),
        paint(C.dim, (t.assignee or "unassigned") .. " · " .. ago(epoch(t.updated_at))) .. " ", w),
      "   " .. fit(t.subject, w - 4),
      spread("   " .. paint(C.blue, "↗ " .. link(front_url(t), short_url(front_url(t)))),
        t.session and (paint(C.green, session_link(t.session, "▶ session open")) .. " ") or "", w),
    }
    if t.replied_at then
      local card = blocks[#blocks]
      card[#card + 1] = "   " .. paint(C.bold .. C.yellow, "↩ customer replied " .. ago(epoch(t.replied_at)))
    end
    local ex = view.exports and view.exports[t.ticket]
    if ex then
      local head = "⇣ " .. (ex.count > 1 and (ex.count .. " exports") or "export") .. " running " .. ex.elapsed
      local card = blocks[#blocks]
      card[#card + 1] = "   " .. paint(C.cyan, head)
        .. (ex.progress and paint(C.dim, " · " .. fit(ex.progress, math.max(w - 7 - len(head), 4))) or "")
    end
  end
  if #mine > 0 then
    blocks[#blocks + 1] = { "", rule("Needs you", w, C.bold .. C.yellow) }
    for _, t in ipairs(mine) do ticket(t, "●", C.yellow) end
  end
  if #working > 0 then
    blocks[#blocks + 1] = { "", rule("Working on", w, C.bold .. C.green) }
    for _, t in ipairs(working) do ticket(t, "▶", C.green) end
  end
  if #rest > 0 then
    blocks[#blocks + 1] = { "", rule("Open", w, C.dim) }
    for _, t in ipairs(rest) do ticket(t, "○", C.dim) end
  end
  stack(out, h, blocks, function(k)
    return paint(C.dim, fit(" + " .. k .. " more, listed by "
      .. (picker or "Claude: Pick Support Tickets…"), w))
  end)
  show_problems(out, w, h - #out)
  draw(out, h)
end

-- Running exports ---------------------------------------------------------------

-- "1-02:03:04", "02:03:04" or "03:04" (ps etime) -> "1d2h", "2h03m", "3m".
local function elapsed(e)
  local d, h, m, s = e:match("^(%d+)%-(%d+):(%d+):(%d+)$")
  if not d then h, m, s = e:match("^(%d+):(%d+):(%d+)$") end
  if not h then m, s = e:match("^(%d+):(%d+)$") end
  d, h, m = tonumber(d) or 0, tonumber(h) or 0, tonumber(m) or 0
  if d > 0 then return d .. "d" .. h .. "h" end
  if h > 0 then return string.format("%dh%02dm", h, m) end
  return math.max(m, 1) .. "m"
end

-- The last non-empty line of a file, without a leading "12:34:56Z " time.
local function last_line(path)
  local f = io.open(path, "rb")
  if f == nil then return nil end
  local size = f:seek("end")
  f:seek("set", math.max(size - 4096, 0))
  local tail = f:read("*a") or ""
  f:close()
  local line
  for l in tail:gmatch("[^\r\n]+") do if l:match("%S") then line = l end end
  return line and (line:gsub("^%d%d:%d%d:%d%dZ?%s+", ""))
end

-- ticket ID -> { count, oldest elapsed time, progress line }, for each ticket
-- with an export_command process whose command line has the ticket's ID.
local function running_exports()
  if not export_command or state == nil then return {} end
  local r = rex.exec({ "ps", "-axo", "pid=,etime=,command=" }, { env = { PATH = PATH }, timeout = 5 })
  if r == nil or not r.ok then return {} end
  local found = {}
  -- The program itself, or the script an interpreter (bash, python3) runs:
  -- the first or second word ends with export_command. A shell command that
  -- only mentions it, such as a grep of its log, doesn't count.
  local function is_export(command)
    local first, second = command:match("^(%S+)%s*(%S*)")
    for _, word in ipairs{ first or "", second or "" } do
      if word:sub(-#export_command) == export_command then return true end
    end
    return false
  end
  for line in r.stdout:gmatch("[^\n]+") do
    local pid, etime, command = line:match("^%s*(%d+)%s+(%S+)%s+(.*)$")
    if command and is_export(command) then
      for _, t in ipairs(state.tickets or {}) do
        local at = command and command:find(t.ticket, 1, true)
        if at and not command:sub(at + #t.ticket, at + #t.ticket):match("%d") then
          local e = found[t.ticket] or { count = 0 }
          e.count = e.count + 1
          if e.elapsed == nil then e.elapsed = elapsed(etime) end
          -- Where it writes its output, e.g. a nohup log.
          local o = rex.exec({ "lsof", "-a", "-p", pid, "-d", "1", "-Fn" }, { env = { PATH = PATH }, timeout = 5 })
          local out = o and o.ok and o.stdout:match("\nn(/[^\n]+)")
          if out and not out:match("^/dev/") then e.progress = last_line(out) or e.progress end
          found[t.ticket] = e
        end
      end
    end
  end
  return found
end

-- The ID of the launch session open for a ticket, found by its tab label, or nil.
local function session_open(tab)
  local list = rex.call("session.attach_all", { event_scope = "session" })
  for _, s in ipairs((list and list.sessions) or {}) do
    local v = rex.session.view{ session_id = s.session_id }
    for _, win in ipairs((v and v.windows) or {}) do
      if win.label == tab then return s.session_id end
    end
  end
  return nil
end

-- Status items: one per ticket, blocked when it needs you; clear those that
-- are gone. Between checks, only report when a ticket moved in or out of
-- needing you, as sessions open and close and exports start and end.
local reported = nil   -- what the last report said needs you
local function report_items(force)
  local list = (state and state.tickets) or {}
  local needs, key = {}, {}
  for _, t in ipairs(list) do
    if needs_now(t, state.me) then
      needs[t.ticket] = true
      key[#key + 1] = t.ticket
    end
  end
  key = table.concat(key, ",")
  if not force and key == reported then return end
  reported = key
  -- The pickers read this from the state file, so they agree with the board.
  for _, t in ipairs(list) do t.needs = needs[t.ticket] == true end
  save()
  local now, mine = {}, 0
  for _, t in ipairs(list) do
    local id = "ticket/" .. t.ticket:gsub("[^%w_.+-]", "-")
    now[id] = true
    local n = needs[t.ticket]
    if n then mine = mine + 1 end
    report{ state = n and "blocked" or "idle", kind = n and "question" or nil,
            id = id, app = "support", title = t.ticket,
            msg = (t.replied_at and "Customer replied · " or "") .. t.status .. " · " .. (t.assignee or "unassigned") .. " · " .. t.subject }
  end
  for id in pairs(shown) do
    if not now[id] then report{ state = "clear", id = id } end
  end
  shown = now
  report{ state = "idle", app = "support",
          msg = mine .. (mine == 1 and " ticket needs you" or " tickets need you")
            .. ", " .. #list .. " open or waiting" }
end

local function poll()
  if replaced() then return end
  view.last_try = os.time()
  view.check_soon = nil
  os.remove(CHECK_NOW)
  view.busy = "checking Front…"
  report{ state = "working", app = "support", msg = view.busy }
  render()
  local watch = {}
  for _, t in ipairs((state and state.tickets) or {}) do
    if under_way(t) then watch[#watch + 1] = t.conversation end
  end
  local result, cost = check(watch)
  view.busy = nil
  if result == nil then
    view.failure = tostring(cost)
    report{ state = "error", app = "support", msg = "Front check failed; see the terminal" }
    render()
    return
  end
  view.failure = nil

  -- The check lists every open or waiting ticket, so it replaces the list:
  -- a ticket that was resolved, or moved to another inbox, drops out.
  -- A customer message newer than both the team's last reply and when you
  -- started on the ticket is one you haven't seen.
  local activity, started = {}, {}
  for _, a in ipairs(result.activity or {}) do activity[a.conversation] = a end
  for _, t in ipairs((state and state.tickets) or {}) do started[t.conversation] = t.started_at end
  local list, seen = {}, {}
  for _, t in ipairs(result.tickets) do
    if (t.category == "open" or t.category == "waiting") and not seen[t.conversation] then
      seen[t.conversation] = true
      t.session = rex.args.workspace and session_open(rex.args.workspace .. " " .. t.ticket) or nil
      t.started_at = under_way(t) and (started[t.conversation] or os.time()) or nil
      -- Only tickets under way are read; on the others it doesn't matter,
      -- since they need you anyway.
      local a = activity[t.conversation]
      local inbound = a and epoch(a.last_inbound_at)
      if inbound and t.started_at
          and inbound > math.max(epoch(a.last_outbound_at) or 0, t.started_at) then
        t.replied_at = a.last_inbound_at
      end
      list[#list + 1] = t
    end
  end
  state = { inbox = inbox, me = result.me, tickets = list,
            checked_at = os.date("!%Y-%m-%dT%H:%M:%SZ"), checked_at_local = clock(os.time(), true) }
  save()
  view.checked, view.cost = os.time(), tonumber(cost)
  report_items(true)
  render()
end

-- Every 30 seconds: which tickets have a session open or an export running,
-- so a ticket you start on leaves "Needs you" without waiting for a check.
local function under_way_refresh()
  if replaced() then return end
  local was = {}
  for _, t in ipairs((state and state.tickets) or {}) do was[t.ticket] = under_way(t) end
  if export_command then view.exports = running_exports() end
  for _, t in ipairs((state and state.tickets) or {}) do
    t.session = rex.args.workspace and session_open(rex.args.workspace .. " " .. t.ticket) or nil
    -- Work on it just stopped (its session closed, its export ended): you
    -- may have resolved it, so check now rather than at the next interval.
    if was[t.ticket] and not under_way(t) then view.check_soon = true end
    if under_way(t) then t.started_at = t.started_at or os.time() else t.started_at = nil end
  end
  report_items(false)
  render()
end
refresh_shifts()
under_way_refresh()
rex.every(30, under_way_refresh)
-- A session, tab or pane closing anywhere (the watcher runs with --all): if
-- it was a ticket's session, check Front now instead of waiting for the next
-- check or the 30-second refresh. One close sends several events (pane, tab,
-- session), so they're handled once, a second after the first.
local closing = false
local function closed()
  if closing then return end
  closing = true
  rex.after(1, function()
    closing = false
    under_way_refresh()
    if view.check_soon then poll() end
  end)
end
rex.on("session_destroyed", closed)
rex.on("window_closed", closed)
rex.on("block_closed", closed)
poll()
-- Check when the interval for now has passed since the last check, so going
-- on call shortens the wait at once. A failed check waits a full interval too.
rex.every(15, function()
  if view.busy or replaced() then return end
  refresh_shifts()
  local asked = io.open(CHECK_NOW, "r")
  if asked then asked:close(); os.remove(CHECK_NOW) end
  if asked or view.check_soon or os.time() - (view.last_try or 0) >= interval() then
    poll()
  end
end)
rex.every(15, render)   -- keeps the countdown and ages current
-- rex do prints a "listening" line once the script is set up; draw over it.
rex.after(0.5, render)
